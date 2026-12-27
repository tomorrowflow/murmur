import Foundation
import AVFoundation
import WhisperKit
import AppKit
import SharedModels
import CoreAudio
import IOKit.pwr_mgt

protocol AudioTranscriptionManagerDelegate: AnyObject {
    func audioLevelDidUpdate(db: Float)
    func transcriptionDidStart()
    func transcriptionDidComplete(text: String, audioDurationSeconds: Double)
    func transcriptionDidFail(error: String)
    func recordingWasCancelled()
    func recordingWasSkippedDueToSilence()
    /// A dictation cancelled with Escape, transcribed anyway to keep in History.
    func cancelledTranscriptionDidComplete(text: String, audioDurationSeconds: Double)
    /// The live preview's latest partial transcript while recording.
    func liveTranscriptDidUpdate(_ text: String)
}

extension AudioTranscriptionManagerDelegate {
    func liveTranscriptDidUpdate(_ text: String) {}
    func cancelledTranscriptionDidComplete(text: String, audioDurationSeconds: Double) {}
}

class AudioTranscriptionManager {
    weak var delegate: AudioTranscriptionManagerDelegate?
    
    /// Owns the AVAudioEngine, its input tap, the sample buffer and Bluetooth recovery.
    private let recorder = AudioEngineRecorder(
        configuration: .init(label: "stt", targetSampleRate: 16000)
    )

    private let sampleRate: Double = 16000
    private var maxBufferSamples: Int {
        let seconds = UserDefaults.standard.integer(forKey: "ptt.maxRecordingSeconds")
        if seconds == 0 { return Int.max }  // Unlimited
        let effectiveSeconds = seconds > 0 ? seconds : 300  // Default 5 minutes
        return 16000 * effectiveSeconds
    }

    // Recording state
    var isRecording: Bool { recorder.isRecording }
    /// Between the end of a recording and its transcript.
    private(set) var isProcessing = false
    /// Cancelled with Escape: the transcript is dropped (`.drop`) or only kept in History.
    private enum Cancelled { case drop, keepInHistory }
    /// Counts recordings, so a cancel sticks to the recording it was meant for even if
    /// the next one starts before this one's transcript is done.
    private var recordingNumber = 0
    private var transcribingNumber = 0
    private var cancelledRecordings: [Int: Cancelled] = [:]
    private var cancelled: Cancelled? { cancelledRecordings[transcribingNumber] }
    /// Who hears about the transcript's progress: nobody once the dictation was cancelled.
    private var progressDelegate: AudioTranscriptionManagerDelegate? { cancelled == nil ? delegate : nil }
    /// Held while recording so the Mac doesn't sleep mid-dictation.
    private var sleepAssertion: IOPMAssertionID = 0

    private func holdSleepAssertion() {
        guard sleepAssertion == 0, UserDefaults.standard.object(forKey: "stt.preventSleep") as? Bool ?? true else { return }
        let ok = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Murmur is recording dictation" as CFString,
            &sleepAssertion
        )
        if ok != kIOReturnSuccess { sleepAssertion = 0 }
    }

    private func releaseSleepAssertion() {
        guard sleepAssertion != 0 else { return }
        IOPMAssertionRelease(sleepAssertion)
        sleepAssertion = 0
    }

    /// "auto" or an ISO 639-1 code. English by default, which matches the old hard-coded value.
    static var whisperLanguage: String {
        UserDefaults.standard.string(forKey: "stt.language") ?? "en"
    }

    /// Called once when the first audio buffer arrives after starting recording.
    /// Used to detect when Bluetooth mic profile switch is complete.
    var onMicReady: (() -> Void)? {
        get { recorder.onMicReady }
        set { recorder.onMicReady = newValue }
    }

    // Transcription state
    private var isTranscribing = false

    init() {
        requestMicrophonePermission()

        recorder.onLevel = { [weak self] db in
            self?.delegate?.audioLevelDidUpdate(db: db)
        }
        recorder.onSamples = { LiveTranscriber.shared.feed($0) }
        recorder.onBufferLimit = { [weak self] in
            print("⚠️ Audio buffer limit reached. Auto-stopping recording.")
            self?.stopRecording()
        }
        recorder.onStartFailure = { [weak self] message in
            self?.abandonSession(reason: message)
        }
        recorder.onEngineLost = { [weak self] message in
            self?.abandonSession(reason: message)
        }
    }

    /// The engine died or never came up. Undo everything `startRecording` set up and tell the UI.
    private func abandonSession(reason: String) {
        AudioDucker.shared.restore()
        MediaRemoteController.shared.resumeIfWePaused()
        releaseSleepAssertion()
        endLivePreview()
        delegate?.transcriptionDidFail(error: reason)
    }

    private func requestMicrophonePermission() {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            if granted {
                print("Microphone permission granted")
            } else {
                print("Microphone permission denied")
                DispatchQueue.main.async {
                    self.showPermissionAlert()
                }
            }
        }
    }
    
    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "Microphone Permission Required"
        alert.informativeText = "Please grant microphone access in System Settings > Privacy & Security > Microphone"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
    
    /// Discard any audio captured so far (used after Bluetooth mic warmup).
    func clearAudioBuffer() {
        recorder.clearBuffer()
    }

    func toggleRecording() {
        // A stop is always honoured, even mid-start: the recorder serializes its engine
        // work, so the teardown runs once the in-flight start finishes. Dropping it here
        // would strand a live recording with no way to stop it.
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    func startRecording() {
        let authStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        if authStatus == .denied || authStatus == .restricted {
            delegate?.transcriptionDidFail(error: "Microphone access denied. Enable it in System Settings > Privacy & Security > Microphone.")
            showPermissionAlert()
            return
        }

        recordingNumber += 1
        holdSleepAssertion()
        Task { @MainActor [weak self] in
            LiveTranscriber.shared.begin { text in self?.delegate?.liveTranscriptDidUpdate(text) }
        }
        let limit = maxBufferSamples
        let mode = AudioDuckMode.current
        if mode.ducksRecording {
            AudioDucker.shared.duck()
        }
        if mode.pausesMediaDuringRecording {
            // Gate the engine start on the pause snapshot resolving. The AVAudioEngine +
            // Bluetooth profile switch can disrupt Now Playing state mid-snapshot — if the
            // snapshot races ahead, it can read a transient "not playing" and skip the pause,
            // letting the video resume itself when routing settles. `isRecording` still flips
            // immediately, so a release during the gate stops the session rather than being
            // dropped on the floor.
            recorder.start(maxBufferSamples: limit) { launch in
                MediaRemoteController.shared.pause { launch() }
            }
        } else {
            recorder.start(maxBufferSamples: limit)
        }
    }

    private func endLivePreview() {
        Task { @MainActor in LiveTranscriber.shared.end() }
    }

    /// Escape: cancels the recording or the transcript in progress. With `keepInHistory`
    /// the audio is still transcribed, quietly, for History. False if there was nothing to cancel.
    func cancelWithEscape(keepInHistory: Bool) -> Bool {
        if isRecording {
            NSLog("Dictation: cancelled with Escape while recording\(keepInHistory ? ", transcribing it for History" : "")")
            if keepInHistory {
                cancelledRecordings[recordingNumber] = .keepInHistory
                stopRecording()
                delegate?.recordingWasCancelled()
            } else {
                cancelRecording()
            }
            return true
        }
        if isProcessing, cancelled == nil {
            NSLog("Dictation: cancelled with Escape while transcribing\(keepInHistory ? ", keeping it for History" : "")")
            cancelledRecordings[transcribingNumber] = keepInHistory ? .keepInHistory : .drop
            delegate?.recordingWasCancelled()
            return true
        }
        return false
    }


    func stopRecording() {
        // AppKit and playback state stay on main; the recorder serializes its teardown behind
        // any start still in flight, so releasing the key mid-warm-up still stops cleanly.
        releaseSleepAssertion()
        endLivePreview()
        AudioDucker.shared.restore()
        MediaRemoteController.shared.resumeIfWePaused()

        let number = recordingNumber
        recorder.stop { [weak self] samples in
            guard let self = self else { return }
            print("\u{23F9} Recording stopped")
            print("Captured \(samples.count) audio samples")
            Task { @MainActor in
                self.isProcessing = true
                self.transcribingNumber = number
                await self.processRecording(samples: samples)
                self.cancelledRecordings[number] = nil
                self.isProcessing = false
            }
        }
    }

    /// Cancel an in-flight recording.
    /// - Parameter asSilence: when true, routes to `recordingWasSkippedDueToSilence`
    ///   instead of `recordingWasCancelled`. Used by the auto-record silence
    ///   timeout so the UI shows "skipped due to silence" rather than the
    ///   louder "recording cancelled" notification.
    func cancelRecording(asSilence: Bool = false) {
        AudioDucker.shared.restore()
        MediaRemoteController.shared.resumeIfWePaused()
        releaseSleepAssertion()
        endLivePreview()
        recorder.cancel()

        print(asSilence ? "Recording cancelled \u{2014} silence timeout" : "Recording cancelled")

        if asSilence {
            delegate?.recordingWasSkippedDueToSilence()
        } else {
            delegate?.recordingWasCancelled()
        }
    }

    
    @MainActor
    private func processRecording(samples: [Float]) async {
        guard !samples.isEmpty else {
            print("No audio recorded")
            // Nothing to transcribe; ensure UI resets
            progressDelegate?.recordingWasSkippedDueToSilence()
            return
        }

        // Skip extremely short recordings to avoid spurious transcriptions.
        // Anything under ~0.6s is almost always a stray double-tap or clipped
        // start; Whisper/Parakeet hallucinate single tokens on zero-padded
        // sub-second audio.
        let durationSeconds = Double(samples.count) / sampleRate
        let minDurationSeconds: Double = 0.60
        if durationSeconds < minDurationSeconds {
            print("Recording too short (\(String(format: "%.2f", durationSeconds))s). Skipping transcription.")
            progressDelegate?.recordingWasSkippedDueToSilence()
            return
        }

        // Calculate RMS (Root Mean Square) to detect silence
        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))
        let db = 20 * log10(max(rms, 0.00001))

        // Threshold for silence detection (stricter to avoid false positives)
        // Lowered to -55dB to capture quieter audio
        let silenceThreshold: Float = -55.0

        if db < silenceThreshold {
            print("Audio too quiet (RMS: \(rms), dB: \(db)). Skipping transcription.")
            // Reset the status bar icon when skipping quiet audio
            progressDelegate?.recordingWasSkippedDueToSilence()
            return
        }

        // Long pauses and leading/trailing silence go before transcription: less to transcribe,
        // fewer words made up from quiet stretches. History keeps the full recording length.
        recordedSeconds = durationSeconds
        let samples = UserDefaults.standard.object(forKey: Self.trimSilenceKey) as? Bool ?? true
            ? SilenceTrimmer.trim(samples, sampleRate: sampleRate) : samples
        if samples.count < Int(durationSeconds * sampleRate) {
            print(String(format: "Silence trimmed: %.1fs → %.1fs", durationSeconds, Double(samples.count) / sampleRate))
        }

        // Start transcription
        progressDelegate?.transcriptionDidStart()
        isTranscribing = true

        // Route to appropriate transcriber based on selected engine
        switch ModelStateManager.shared.selectedEngine {
        case .whisperKit:
            await transcribeWithWhisperKit(samples: samples)
        case .parakeet:
            await transcribeWithParakeet(samples: samples)
        }
    }

    @MainActor
    private func transcribeWithWhisperKit(samples: [Float]) async {
        // Load model if not already loaded
        if ModelStateManager.shared.loadedWhisperKit == nil {
            if let selectedModel = ModelStateManager.shared.selectedModel {
                _ = await ModelStateManager.shared.loadModel(selectedModel)
            }
        }

        guard let whisperKit = ModelStateManager.shared.loadedWhisperKit else {
            print("WhisperKit not initialized - please select and download a model in Settings")
            isTranscribing = false
            progressDelegate?.transcriptionDidFail(error: "No WhisperKit model loaded. Please select a model in Settings.")
            return
        }

        // Pad short audio with 1 second of silence to improve transcription reliability
        let paddingThresholdSeconds = 1.5
        let paddingDurationSeconds = 1.0
        let minSamplesForPadding = Int(paddingThresholdSeconds * sampleRate)
        let paddingSamples = Int(paddingDurationSeconds * sampleRate)

        var paddedBuffer = samples
        if samples.count < minSamplesForPadding {
            paddedBuffer.append(contentsOf: [Float](repeating: 0.0, count: paddingSamples))
            print("Padded short audio with \(paddingDurationSeconds)s of silence")
        }

        print("Transcribing \(samples.count) samples (\(Double(samples.count) / sampleRate) seconds) with WhisperKit...")

        do {
            // Serialize shared-model access with background call transcription.
            let transcriptionResult = try await TranscriptionEngineGate.shared.run {
                try await whisperKit.transcribe(
                    audioArray: paddedBuffer,
                    decodeOptions: DecodingOptions(
                        verbose: false,
                        task: .transcribe,
                        language: Self.whisperLanguage == "auto" ? nil : Self.whisperLanguage,
                        temperature: 0.0,
                        temperatureFallbackCount: 3,
                        sampleLength: 224,
                        topK: 5,
                        usePrefillPrompt: true,
                        usePrefillCache: true,
                        detectLanguage: Self.whisperLanguage == "auto",
                        skipSpecialTokens: true,
                        withoutTimestamps: true,
                        clipTimestamps: [],
                        suppressBlank: true,
                        supressTokens: nil
                    )
                )
            }

            isTranscribing = false

            if let firstResult = transcriptionResult.first {
                let transcription = firstResult.text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
                handleTranscriptionResult(transcription, samples: samples)
            } else {
                // WhisperKit returns an empty array for near-silent or clipped
                // audio. Without a delegate callback here the overlay stays on
                // "Transcribing" and `sttPushToTalkActive` never clears, so
                // `isAudioBusy()` blocks every queued recap until relaunch.
                print("WhisperKit returned no segments — treating as silence")
                progressDelegate?.recordingWasSkippedDueToSilence()
            }
        } catch {
            print("WhisperKit transcription error: \(error)")
            isTranscribing = false
            progressDelegate?.transcriptionDidFail(error: "Transcription failed: \(error.localizedDescription)")
        }
    }

    @MainActor
    private func transcribeWithParakeet(samples: [Float]) async {
        // Load model if not already loaded
        if ModelStateManager.shared.loadedParakeetTranscriber == nil ||
           ModelStateManager.shared.parakeetLoadingState != .loaded {
            await ModelStateManager.shared.loadParakeetModel()
        }

        guard let transcriber = ModelStateManager.shared.loadedParakeetTranscriber,
              transcriber.isReady else {
            print("Parakeet not initialized - please select Parakeet in Settings and wait for model to load")
            isTranscribing = false
            progressDelegate?.transcriptionDidFail(error: "No Parakeet model loaded. Please wait for model to download in Settings.")
            return
        }

        // Pad short audio with 1 second of silence to improve transcription reliability
        let paddingThresholdSeconds = 1.5
        let paddingDurationSeconds = 1.0
        let minSamplesForPadding = Int(paddingThresholdSeconds * sampleRate)
        let paddingSamples = Int(paddingDurationSeconds * sampleRate)

        var paddedBuffer = samples
        if samples.count < minSamplesForPadding {
            paddedBuffer.append(contentsOf: [Float](repeating: 0.0, count: paddingSamples))
            print("Padded short audio with \(paddingDurationSeconds)s of silence")
        }

        print("Transcribing \(samples.count) samples (\(Double(samples.count) / sampleRate) seconds) with Parakeet...")

        do {
            // Serialize shared-model access with background call transcription.
            let transcription = try await TranscriptionEngineGate.shared.run {
                try await transcriber.transcribe(audioSamples: paddedBuffer, vocabulary: VocabularyBooster.dictionaryTerms)
            }
            isTranscribing = false
            handleTranscriptionResult(transcription, samples: samples)
        } catch {
            print("Parakeet transcription error: \(error)")
            isTranscribing = false
            progressDelegate?.transcriptionDidFail(error: "Transcription failed: \(error.localizedDescription)")
        }
    }

    @MainActor
    private func handleTranscriptionResult(_ rawTranscription: String, samples: [Float]) {
        let transcription = rawTranscription.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        let durationSeconds = Double(samples.count) / sampleRate
        if STTHallucinationFilter.isLikelyHallucination(transcription, audioDurationSeconds: durationSeconds) {
            print("Skipping likely hallucination on short audio (\(String(format: "%.2f", durationSeconds))s): \"\(transcription)\"")
            progressDelegate?.recordingWasSkippedDueToSilence()
            return
        }
        if !transcription.isEmpty {
            finishTranscription(transcription, durationSeconds: durationSeconds)
        } else {
            print("No transcription generated (possibly silence)")
            progressDelegate?.recordingWasSkippedDueToSilence()
        }
    }

    @MainActor
    static let trimSilenceKey = "stt.trimSilence"
    /// Length of the recording as captured, before silence trimming.
    private var recordedSeconds: Double = 0

    private func finishTranscription(_ rawText: String, durationSeconds: Double) {
        let transcription = TextReplacements.shared.processText(rawText)
        switch cancelled {
        case .drop?:
            return
        case .keepInHistory?:
            delegate?.cancelledTranscriptionDidComplete(text: transcription, audioDurationSeconds: max(durationSeconds, recordedSeconds))
            return
        case nil:
            break
        }
        print("Transcription: \"\(transcription)\"")
        // The delegate writes history once it knows the final (possibly refined) text.
        delegate?.transcriptionDidComplete(text: transcription, audioDurationSeconds: max(durationSeconds, recordedSeconds))
    }

}
