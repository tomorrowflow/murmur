import Foundation
import AVFoundation
import AppKit
import SharedModels
import CoreAudio
import WhisperKit
import FluidAudio

protocol OpenClawRecordingManagerDelegate: AnyObject {
    func openClawAudioLevelDidUpdate(db: Float)
    func openClawDidStartProcessing()
    /// What is happening between the end of the question and the first words of the answer.
    func openClawStageDidChange(_ stage: String)
    /// `sentences` is the answer as the overlay shows it: the spoken sentences, in order.
    func openClawDidReceiveResponse(text: String, sentences: [String])
    func openClawDidFinish(question: String, answer: String)
    func openClawDidFail(error: String)
    func openClawRecordingWasCancelled()
    func openClawTTSDidStart()
    /// The sentence at this index of `OpenClawResponseFilter.spokenSentences` starts playing.
    func openClawTTSWillSpeak(sentenceIndex: Int)
    func openClawTTSDidFinish()
}

class OpenClawRecordingManager: OpenClawManagerDelegate {
    weak var delegate: OpenClawRecordingManagerDelegate?

    private let openClawManager: OpenClawManager

    // Audio properties
    /// Owns the AVAudioEngine, its input tap, the sample buffer and Bluetooth recovery.
    private let recorder = MicrophoneRecorder(
        configuration: .init(label: "openclaw", targetSampleRate: 16000)
    )
    private let sampleRate: Double = 16000
    private var maxBufferSamples: Int {
        let seconds = UserDefaults.standard.integer(forKey: "ptt.maxRecordingSeconds")
        if seconds == 0 { return Int.max }  // Unlimited
        let effectiveSeconds = seconds > 0 ? seconds : 300  // Default 5 minutes
        return 16000 * effectiveSeconds
    }

    // State
    var isRecording: Bool { recorder.isRecording }
    var isProcessing = false
    private var escapeGlobalMonitor: Any?
    private var escapeLocalMonitor: Any?

    /// Called once when the first audio buffer arrives after starting recording.
    /// Used to detect when Bluetooth mic profile switch is complete.
    var onMicReady: (() -> Void)? {
        get { recorder.onMicReady }
        set { recorder.onMicReady = newValue }
    }

    // Response tracking
    private var currentRunId: String?
    private var responseWatchdog: DispatchWorkItem?
    private var accumulatedResponse = ""
    private var lastTranscription = ""
    private var currentTTSTask: Task<Void, Never>?

    // Streaming TTS (all accessed on main thread only)
    private var ttsQueuedCount = 0  // number of complete sentences already queued
    private var ttsSentenceQueue: [(index: Int, text: String)] = []
    /// Every sentence handed to speech this run, by index. These rows are fixed: the overlay
    /// shows them as queued, whatever the rest of the stream (or the final text) does.
    private var queuedSentences: [String] = []

    /// Holds speech at the current sentence; the stream and the queue keep going (main thread).
    private(set) var isPaused = false

    /// Silences the voice; sentences still advance at their natural pace.
    var isMuted: Bool {
        get { UserDefaults.standard.bool(forKey: "openClaw.muted") }
        set {
            UserDefaults.standard.set(newValue, forKey: "openClaw.muted")
            activeWavPlayer?.volume = newValue ? 0 : 1
        }
    }

    func togglePause() {
        isPaused.toggle()
        print("OpenClaw: speech \(isPaused ? "paused" : "resumed")")
    }

    /// The overlay rows for `filtered`: the queued sentences, then whatever follows them.
    private func displaySentences(for filtered: String) -> [String] {
        let all = OpenClawResponseFilter.spokenSentences(filtered)
        return queuedSentences + all.dropFirst(queuedSentences.count)
    }
    private var ttsQueueTask: Task<Void, Never>?
    /// Incremented on every consumer start so a cancelled task's epilogue
    /// can't nil out the handle of a newer consumer that replaced it.
    private var ttsQueueGeneration = 0
    private var ttsFinishSignaled = false
    private var ttsSpeaking = false
    /// The AVAudioPlayer currently rendering a Kokoro WAV chunk, kept so
    /// `cancelStreamingTTS()` can stop it mid-buffer instead of waiting for
    /// the 100ms cancellation poll inside `playWavData` to elapse.
    private var activeWavPlayer: AVAudioPlayer?

    /// True while a Kokoro TTS sentence is actively
    /// playing audio. Lets the rest of the app distinguish "answer streaming
    /// in" (no audio yet) from "speaker is talking, interruptible".
    var isTTSPlaying: Bool { ttsSpeaking }

    /// True while the TTS pipeline is alive — actively rendering a sentence
    /// OR between sentences with more queued. Use this for "is OpenClaw
    /// currently delivering an answer?" decisions like interrupt eligibility,
    /// since a double-tap during a brief inter-sentence gap should still
    /// interrupt cleanly.
    var isAnswering: Bool { ttsQueueTask != nil }

    init(openClawManager: OpenClawManager) {
        self.openClawManager = openClawManager
        openClawManager.delegate = self

        recorder.onLevel = { [weak self] db in
            self?.delegate?.openClawAudioLevelDidUpdate(db: db)
        }
        recorder.onBufferLimit = { [weak self] in
            print("OpenClaw: buffer limit reached. Auto-stopping.")
            self?.stopRecording()
        }
        recorder.onStartFailure = { [weak self] message in
            self?.abandonSession(reason: message)
        }
        recorder.onEngineLost = { [weak self] message in
            self?.abandonSession(reason: message)
        }
    }

    /// The engine died or never came up. Undo what `startRecording` set up and tell the UI.
    private func abandonSession(reason: String) {
        AudioDucker.shared.restore()
        removeEscapeMonitor()
        delegate?.openClawDidFail(error: reason)
    }

    // MARK: - Recording Control

    /// Discard any audio captured so far (used after Bluetooth mic warmup).
    func clearAudioBuffer() {
        recorder.clearBuffer()
    }

    func toggleRecording() {
        // A stop is always honoured, even mid-start: the recorder serializes its engine work,
        // so the teardown runs once the in-flight start finishes.
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    func cancelRecording() {
        if isRecording {
            recorder.cancel()
            AudioDucker.shared.restore()
            removeEscapeMonitor()
            cancelStreamingTTS()
            print("OpenClaw: recording cancelled")
            delegate?.openClawRecordingWasCancelled()
        } else if isProcessing {
            // Cancel in-flight request
            if let runId = currentRunId {
                openClawManager.abortChat(runId: runId)
            }
            cancelStreamingTTS()
            endProcessing()
            accumulatedResponse = ""
            delegate?.openClawRecordingWasCancelled()
        }
    }

    private func startRecording() {
        accumulatedResponse = ""
        currentRunId = nil

        // Escape key monitors (global for other apps, local for our app)
        let escapeHandler: (NSEvent) -> Void = { [weak self] event in
            if event.keyCode == 53 {
                if self?.isRecording == true || self?.isProcessing == true {
                    print("OpenClaw: cancelled by Escape key")
                    DispatchQueue.main.async {
                        self?.cancelRecording()
                    }
                }
            }
        }
        escapeGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: escapeHandler)
        escapeLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                escapeHandler(event)
                return nil
            }
            return event
        }

        if AudioDuckMode.current.ducksRecording { AudioDucker.shared.duck() }
        recorder.start(maxBufferSamples: maxBufferSamples)
        print("OpenClaw: recording started")
    }


    private func stopRecording() {
        // The Escape monitors stay installed until the run ends (see
        // `endProcessing`) so the user can also abort the request phase.
        AudioDucker.shared.restore()
        recorder.stop { [weak self] samples in
            self?.handleCapturedAudio(samples)
        }
    }

    /// Validate what the mic captured and, if it is worth sending, transcribe it.
    private func handleCapturedAudio(_ samples: [Float]) {
        print("OpenClaw: recording stopped (\(samples.count) samples)")

        // Validate audio
        guard !samples.isEmpty else {
            endProcessing()
            delegate?.openClawRecordingWasCancelled()
            return
        }

        let durationSeconds = Double(samples.count) / sampleRate
        // Sub-0.6s clips reliably hallucinate to nonsense after zero-padding,
        // and shipping that to Claude triggers spurious chat sessions.
        if durationSeconds < 0.60 {
            print("OpenClaw: recording too short (\(String(format: "%.2f", durationSeconds))s)")
            endProcessing()
            delegate?.openClawRecordingWasCancelled()
            return
        }

        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))
        let db = 20 * log10(max(rms, 0.00001))
        if db < -55.0 {
            print("OpenClaw: audio too quiet (dB: \(db))")
            endProcessing()
            delegate?.openClawRecordingWasCancelled()
            return
        }

        // Transcribe
        isProcessing = true
        delegate?.openClawDidStartProcessing()
        lastStage = ""
        setStage("Transcribing")

        Task {
            await transcribeAndSend(samples: samples)
        }
    }

    @MainActor
    private func transcribeAndSend(samples: [Float]) async {
        // Pad short audio
        var paddedBuffer = samples
        let minSamplesForPadding = Int(1.5 * sampleRate)
        if samples.count < minSamplesForPadding {
            paddedBuffer.append(contentsOf: [Float](repeating: 0.0, count: Int(sampleRate)))
        }

        // Transcribe using current engine
        var transcription: String?

        switch ModelStateManager.shared.selectedEngine {
        case .whisperKit:
            transcription = await transcribeWithWhisperKit(paddedBuffer)
        case .parakeet:
            transcription = await transcribeWithParakeet(paddedBuffer)
        }

        guard let text = transcription else {
            // The transcriber already reported a specific error via the delegate.
            endProcessing()
            return
        }
        guard !text.isEmpty else {
            // Staying silent ends the conversation; it isn't an error.
            print("OpenClaw: no speech in the recording — closing")
            endProcessing()
            delegate?.openClawRecordingWasCancelled()
            return
        }

        let durationSeconds = Double(samples.count) / sampleRate
        if STTHallucinationFilter.isLikelyHallucination(text, audioDurationSeconds: durationSeconds) {
            print("OpenClaw: dropping likely hallucination on short audio (\(String(format: "%.2f", durationSeconds))s): \"\(text)\"")
            endProcessing()
            delegate?.openClawRecordingWasCancelled()
            return
        }

        lastTranscription = text
        print("OpenClaw: transcription: \"\(text)\"")

        // Ensure WebSocket is connected — waits for the actual handshake
        // instead of a fixed sleep, so slow networks don't drop the question.
        if !openClawManager.isAuthenticated {
            await MainActor.run { setStage("Connecting to OpenClaw") }
            let authenticated = await openClawManager.connectAndWaitForAuth(timeout: 10)
            if !authenticated {
                endProcessing()
                delegate?.openClawDidFail(error: "Not connected to OpenClaw gateway")
                return
            }
        }

        // Send to OpenClaw
        await MainActor.run {
            queuedSentences = []
            setStage("Sending to OpenClaw")
            currentRunId = openClawManager.sendChat(text: text)
            armResponseWatchdog()
        }
    }

    private var lastStage = ""

    private func setStage(_ stage: String) {
        guard stage != lastStage else { return }
        lastStage = stage
        print("OpenClaw: stage — \(stage)")
        delegate?.openClawStageDidChange(stage)
    }

    @MainActor
    private func transcribeWithWhisperKit(_ samples: [Float]) async -> String? {
        if ModelStateManager.shared.loadedWhisperKit == nil {
            if let selectedModel = ModelStateManager.shared.selectedModel {
                _ = await ModelStateManager.shared.loadModel(selectedModel)
            }
        }

        guard let whisperKit = ModelStateManager.shared.loadedWhisperKit else {
            delegate?.openClawDidFail(error: "No WhisperKit model loaded")
            return nil
        }

        do {
            // Serialize shared-model access with background call transcription.
            let result = try await TranscriptionEngineGate.shared.run {
                try await whisperKit.transcribe(
                    audioArray: samples,
                    decodeOptions: DecodingOptions(
                        verbose: false,
                        task: .transcribe,
                        language: "en",
                        temperature: 0.0,
                        temperatureFallbackCount: 3,
                        sampleLength: 224,
                        topK: 5,
                        usePrefillPrompt: true,
                        usePrefillCache: true,
                        skipSpecialTokens: true,
                        withoutTimestamps: true,
                        clipTimestamps: [],
                        suppressBlank: true,
                        supressTokens: nil
                    )
                )
            }
            var text = result.first?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty {
                text = TextReplacements.shared.processText(text)
            }
            return text
        } catch {
            print("OpenClaw: WhisperKit error: \(error)")
            delegate?.openClawDidFail(error: "Transcription failed: \(error.localizedDescription)")
            return nil
        }
    }

    @MainActor
    private func transcribeWithParakeet(_ samples: [Float]) async -> String? {
        if ModelStateManager.shared.loadedParakeetTranscriber == nil ||
           ModelStateManager.shared.parakeetLoadingState != .loaded {
            await ModelStateManager.shared.loadParakeetModel()
        }

        guard let transcriber = ModelStateManager.shared.loadedParakeetTranscriber,
              transcriber.isReady else {
            delegate?.openClawDidFail(error: "No Parakeet model loaded")
            return nil
        }

        do {
            // Serialize shared-model access with background call transcription.
            var text = try await TranscriptionEngineGate.shared.run {
                try await transcriber.transcribe(audioSamples: samples, vocabulary: VocabularyBooster.dictionaryTerms)
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                text = TextReplacements.shared.processText(text)
            }
            return text
        } catch {
            print("OpenClaw: Parakeet error: \(error)")
            delegate?.openClawDidFail(error: "Transcription failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Ends the request phase from any terminal path: clears run state,
    /// retires the response watchdog and removes the Escape monitors.
    ///
    /// These used to be removed in `stopRecording()`, which made the
    /// `isProcessing` branch of the Escape handler unreachable — Escape could
    /// cancel a recording but not the request it turned into.
    private func endProcessing() {
        isProcessing = false
        currentRunId = nil
        cancelResponseWatchdog()
        removeEscapeMonitor()
    }

    /// Longest gap tolerated between the request (or the last streamed delta)
    /// and the next message from the gateway.
    private static let responseTimeout: TimeInterval = 120

    /// Arm the no-response watchdog. Re-armed on every delta, so a long agent
    /// run that keeps streaming is never cut off — only true silence trips it.
    private func armResponseWatchdog() {
        cancelResponseWatchdog()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, self.isProcessing else { return }
            let runId = self.currentRunId
            NSLog("OpenClaw: no response within \(Int(Self.responseTimeout))s — abandoning run")
            if let runId = runId { self.openClawManager.abortChat(runId: runId) }
            self.cancelStreamingTTS()
            self.endProcessing()
            self.delegate?.openClawDidFail(error: "No response from the OpenClaw gateway (timed out)")
        }
        responseWatchdog = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.responseTimeout, execute: item)
    }

    private func cancelResponseWatchdog() {
        responseWatchdog?.cancel()
        responseWatchdog = nil
    }

    private func removeEscapeMonitor() {
        if let monitor = escapeGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            escapeGlobalMonitor = nil
        }
        if let monitor = escapeLocalMonitor {
            NSEvent.removeMonitor(monitor)
            escapeLocalMonitor = nil
        }
    }

    // MARK: - Streaming TTS Playback

    private func startStreamingTTS() {
        let autoTTS = ProcessInfo.processInfo.environment["OPENCLAW_AUTO_TTS"] ?? "true"
        guard autoTTS.lowercased() != "false" else { return }

        ttsQueuedCount = 0
        ttsSentenceQueue = []
        ttsFinishSignaled = false
        ttsSpeaking = false
        ttsQueueTask?.cancel()
        ttsQueueGeneration += 1
        let generation = ttsQueueGeneration

        // Start the queue consumer with look-ahead synthesis
        ttsQueueTask = Task { [weak self] in
            var hasStartedSpeaking = false
            var pendingAudio: Data? = nil  // pre-synthesized audio for the NEXT sentence
            var pendingIndex = 0

            while !Task.isCancelled {
                guard let self = self else { return }

                // Get current audio: either from pre-synthesis or synthesize now
                let currentAudio: Data?
                let currentText: String
                let currentIndex: Int

                if let presynth = pendingAudio {
                    // We already have pre-synthesized audio — just need to dequeue
                    // (the sentence was already removed from queue during pre-synth)
                    pendingAudio = nil

                    // Wait for it to be our turn (check done flag)
                    let done = await MainActor.run {
                        self.ttsSpeaking = true
                        return false
                    }
                    if done { break }

                    currentAudio = presynth
                    currentText = "" // already logged during pre-synth
                    currentIndex = pendingIndex
                } else {
                    // Dequeue next sentence or check if we're done
                    let result: (sentence: (index: Int, text: String)?, done: Bool) = await MainActor.run {
                        if !self.ttsSentenceQueue.isEmpty {
                            let s = self.ttsSentenceQueue.removeFirst()
                            self.ttsSpeaking = true
                            return (s, false)
                        }
                        if self.ttsFinishSignaled {
                            return (nil, true)
                        }
                        return (nil, false)
                    }

                    if result.done { break }

                    guard let sentence = result.sentence else {
                        try? await Task.sleep(nanoseconds: 100_000_000) // 100ms poll
                        continue
                    }

                    currentText = sentence.text
                    currentIndex = sentence.index
                    currentAudio = await self.synthesizeSentence(sentence.text)
                }

                if !hasStartedSpeaking {
                    hasStartedSpeaking = true
                    await MainActor.run { self.delegate?.openClawTTSDidStart() }
                }

                guard let audioData = currentAudio else {
                    // Kokoro failed to synthesize this sentence — skip it.
                    if !currentText.isEmpty {
                        print("OpenClaw: Kokoro synthesis failed, skipping sentence")
                    }
                    await MainActor.run { self.ttsSpeaking = false }
                    continue
                }

                // Peek at the next sentence and pre-synthesize it while playing current
                let nextSentence: (index: Int, text: String)? = await MainActor.run {
                    if !self.ttsSentenceQueue.isEmpty {
                        return self.ttsSentenceQueue.removeFirst()
                    }
                    return nil
                }

                await MainActor.run { self.delegate?.openClawTTSWillSpeak(sentenceIndex: currentIndex) }
                if let next = nextSentence {
                    // Pre-synthesize next in parallel with playback of current
                    async let nextAudio = self.synthesizeSentence(next.text)
                    do { try await self.playWavData(audioData) } catch {}
                    pendingAudio = try? await nextAudio
                    pendingIndex = next.index
                    // If pre-synth failed, put the sentence back
                    if pendingAudio == nil {
                        await MainActor.run {
                            self.ttsSentenceQueue.insert(next, at: 0)
                        }
                    }
                } else {
                    // No next sentence available yet, just play current
                    do { try await self.playWavData(audioData) } catch {}
                }

                await MainActor.run { self.ttsSpeaking = false }
            }

            // Consumer finished — signal TTS complete ONLY if it ended on
            // its own (queue drained after the final delta). If the loop
            // exited because we were cancelled (e.g. the user double-tapped
            // to interrupt mid-speech), do not fire the delegate. Firing it
            // on cancel previously caused armOpenClawAutoMicAfterTTS to
            // schedule a follow-up mic that collided with the manual
            // interrupt recording — the auto-mic work item would fire ~0.4s
            // after the user's recording started and stop it prematurely,
            // then a fresh recording would start in the same overlay when
            // the user released the key.
            let wasCancelled = Task.isCancelled
            await MainActor.run { [weak self] in
                guard let self, self.ttsQueueGeneration == generation else { return }
                self.ttsQueueTask = nil
                if !wasCancelled {
                    self.delegate?.openClawTTSDidFinish()
                }
            }
        }
    }

    private func feedDeltaToTTS(_ filteredText: String) {
        // Dispatch to main thread to synchronize with queue consumer
        DispatchQueue.main.async { [self] in
            let autoTTS = ProcessInfo.processInfo.environment["OPENCLAW_AUTO_TTS"] ?? "true"
            guard autoTTS.lowercased() != "false" else { return }

            // The same sentences the overlay shows, so their indices match.
            let sentences = OpenClawResponseFilter.spokenSentences(filteredText)

            // All but the last sentence are "complete" — the last may still be partial
            let completeSentences = Array(sentences.dropLast())

            // Queue any new complete sentences beyond what we've already queued
            if completeSentences.count > self.ttsQueuedCount {
                let range = self.ttsQueuedCount..<completeSentences.count
                self.ttsSentenceQueue.append(contentsOf: range.map { ($0, completeSentences[$0]) })
                self.queuedSentences.append(contentsOf: completeSentences[range])
                self.ttsQueuedCount = completeSentences.count
                print("OpenClaw: queued sentence(s) \(range) for TTS")
            }
        }
    }

    private func finishStreamingTTS(_ filteredText: String) {
        // Dispatch to main thread to synchronize
        DispatchQueue.main.async { [self] in
            let autoTTS = ProcessInfo.processInfo.environment["OPENCLAW_AUTO_TTS"] ?? "true"
            guard autoTTS.lowercased() != "false" else { return }

            // Queue any remaining text (last partial sentence that wasn't queued during streaming)
            let sentences = OpenClawResponseFilter.spokenSentences(filteredText)
            if sentences.count > self.ttsQueuedCount {
                let range = self.ttsQueuedCount..<sentences.count
                self.ttsSentenceQueue.append(contentsOf: range.map { ($0, sentences[$0]) })
                self.queuedSentences.append(contentsOf: sentences[range])
                print("OpenClaw: queued final sentence(s) \(range) for TTS")
            }

            // Signal the consumer to exit after draining the queue
            self.ttsFinishSignaled = true
        }
    }

    /// Stop any active TTS playback and drain the synthesis queue. Safe to
    /// call from any thread; Kokoro buffer playback is stopped immediately and
    /// the queue consumer task is cancelled. Must be called on the main thread
    /// for thread-safety of the queue arrays.
    func cancelStreamingTTS() {
        ttsQueueTask?.cancel()
        ttsQueueTask = nil
        currentTTSTask?.cancel()
        currentTTSTask = nil
        ttsSentenceQueue.removeAll()
        ttsQueuedCount = 0
        ttsFinishSignaled = false
        ttsSpeaking = false
        isPaused = false

        if let player = activeWavPlayer {
            player.stop()
            activeWavPlayer = nil
        }
    }

    /// WAV data in the OpenClaw voice (Settings → OpenClaw), or nil if no engine is ready.
    private func synthesizeSentence(_ text: String) async -> Data? {
        do {
            print("OpenClaw: synthesizing: \"\(text.prefix(50))...\"")
            guard let audioData = try await ReadAloudSpeech.synthesize(text, for: .openClaw) else {
                print("OpenClaw: no speech engine ready for: \"\(text.prefix(40))...\"")
                return nil
            }
            try Task.checkCancellation()
            return audioData
        } catch is CancellationError {
            return nil
        } catch {
            print("OpenClaw: synthesis failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func playWavData(_ data: Data) async throws {
        try Task.checkCancellation()

        // Write to temporary file and play with AVAudioPlayer
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("kokoro_tts_\(UUID().uuidString).wav")
        try data.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let player = try AVAudioPlayer(contentsOf: tempURL)
        player.prepareToPlay()
        player.volume = isMuted ? 0 : 1
        // Register so an external cancel (interrupt) can stop us mid-buffer.
        await MainActor.run { self.activeWavPlayer = player }

        defer {
            Task { @MainActor in
                if self.activeWavPlayer === player { self.activeWavPlayer = nil }
            }
        }

        // Polls pause and cancel; the player is paused and resumed from here only.
        var playing = false
        while true {
            if Task.isCancelled {
                player.stop()
                throw CancellationError()
            }
            let paused = await MainActor.run { self.isPaused }
            if paused {
                if playing { player.pause(); playing = false }
            } else if !playing {
                player.play()
                playing = true
            } else if !player.isPlaying {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000) // 50ms — tighter loop so cancel feels snappier
        }
    }

    // MARK: - OpenClawManagerDelegate

    func openClawDidConnect() {
        print("OpenClaw: connected and authenticated")
    }

    func openClawDidDisconnect(error: Error?) {
        if let error = error {
            print("OpenClaw: disconnected: \(error.localizedDescription)")
        }
        // A drop mid-run never produces a final message, so without this the
        // status bar stays on "thinking…" and the auto-mic stays suppressed
        // for the rest of the session.
        guard isProcessing else { return }
        cancelStreamingTTS()
        endProcessing()
        delegate?.openClawDidFail(error: error.map {
            "Lost connection to the OpenClaw gateway: \($0.localizedDescription)"
        } ?? "Lost connection to the OpenClaw gateway")
    }

    func openClawDidReceiveDelta(runId: String, text: String, seq: Int) {
        guard runId == currentRunId else { return }
        // Progress: push the no-response deadline out.
        armResponseWatchdog()
        accumulatedResponse = text
        let filtered = OpenClawResponseFilter.filter(text)
        delegate?.openClawDidReceiveResponse(text: filtered, sentences: displaySentences(for: filtered))

        // Start TTS queue on first delta
        if ttsQueueTask == nil {
            startStreamingTTS()
        }
        feedDeltaToTTS(filtered)
    }

    func openClawDidReceiveFinal(runId: String, text: String, seq: Int) {
        guard runId == currentRunId else { return }
        accumulatedResponse = text
        cancelResponseWatchdog()
        isProcessing = false

        let filtered = OpenClawResponseFilter.filter(text)
        print("OpenClaw: final response (\(filtered.count) chars)")

        // Save to history as Q&A
        let historyEntry = "Q: \(lastTranscription)\nA: \(filtered)"
        TranscriptionHistory.shared.addEntry(historyEntry)

        delegate?.openClawDidReceiveResponse(text: filtered, sentences: displaySentences(for: filtered))
        delegate?.openClawDidFinish(question: lastTranscription, answer: filtered)

        // Queue any remaining text for TTS
        finishStreamingTTS(filtered)

        currentRunId = nil
        removeEscapeMonitor()
    }

    func openClawDidReceiveProgress(runId: String, ownSession: Bool, stage: String) {
        guard isProcessing, currentRunId != nil, runId == currentRunId || ownSession else { return }
        // The agent is working (tools can take minutes): push the no-response deadline out.
        armResponseWatchdog()
        setStage(stage)
    }

    func openClawDidReceiveError(runId: String, message: String) {
        guard runId == currentRunId else { return }
        endProcessing()
        cancelStreamingTTS()
        print("OpenClaw: error: \(message)")
        delegate?.openClawDidFail(error: message)
    }

    func openClawDidReceiveAborted(runId: String, partialText: String?) {
        guard runId == currentRunId else { return }
        endProcessing()
        cancelStreamingTTS()
        print("OpenClaw: aborted")
        delegate?.openClawRecordingWasCancelled()
    }
}
