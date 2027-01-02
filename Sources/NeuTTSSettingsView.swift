import AVFoundation
import AppKit
import SwiftUI
import SharedModels
import FluidAudio
import UniformTypeIdentifiers

/// Engine choice, NeuTTS download, voice picker and voice cloning, shown at the top of the Read Aloud tab.
@MainActor
final class NeuTTSSettingsModel: ObservableObject {
    enum Download: Equatable { case idle, running(Double), failed(String) }

    @Published var engine: ReadAloudEngine = .current {
        didSet { UserDefaults.standard.set(engine.rawValue, forKey: ReadAloudEngine.defaultsKey) }
    }
    @Published var selectedVoiceID: String = NeuTTSEngine.selectedVoice?.id ?? "amelia" {
        didSet { UserDefaults.standard.set(selectedVoiceID, forKey: NeuTTSEngine.voiceKey) }
    }
    @Published private(set) var isDownloaded = NeuTTSEngine.isDownloaded
    @Published private(set) var canClone = NeuTTSEngine.canClone
    @Published private(set) var download: Download = .idle
    @Published private(set) var meter: DownloadMeter?
    @Published private(set) var builtIn = NeuTTSEngine.builtInVoices()
    @Published private(set) var cloned = NeuTTSEngine.clonedVoices()
    @Published private(set) var previewing: String?
    @Published var lastError: String?
    private var player: AVAudioPlayer?

    func reload() {
        isDownloaded = NeuTTSEngine.isDownloaded
        canClone = NeuTTSEngine.canClone
        builtIn = NeuTTSEngine.builtInVoices()
        cloned = NeuTTSEngine.clonedVoices()
    }

    /// The model (about 80 MB) and, with `encoder`, the voice encoder for cloning (about 50 MB).
    func downloadFiles(encoder: Bool) async -> Bool {
        let files = NeuTTSEngine.models(token: HuggingFaceAccount.shared.token)
        let report: @Sendable (Double) -> Void = { p in
            Task { @MainActor in
                self.download = .running(p)
                self.meter?.update(fraction: p)
            }
        }
        download = .running(0)
        meter = DownloadMeter(totalBytes: encoder && files.isReady ? 50_000_000 : ModelCatalog.neutts.bytes)
        defer { meter = nil }
        do {
            if !files.isReady { try await files.downloadModel(progress: report) }
            if encoder { try await files.downloadVoiceEncoder(progress: report) }
            download = .idle
            reload()
            return true
        } catch {
            download = .failed(error.localizedDescription)
            return false
        }
    }

    /// Removes the model files; cloned voices are kept.
    func deleteModel() {
        try? FileManager.default.removeItem(at: NeuTTSEngine.modelsFolder)
        if engine == .neutts { engine = .kokoro }
        reload()
    }

    func preview(_ voice: NeuTTSVoice) {
        previewing = voice.id
        Task {
            defer { previewing = nil }
            do {
                let wav = try await NeuTTSEngine.shared.synthesizeWAV(Self.sample(for: voice), voice: voice)
                player = try AVAudioPlayer(data: wav)
                player?.play()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    func delete(_ voice: NeuTTSVoice) {
        Task {
            try? await NeuTTSEngine.shared.deleteClone(voice)
            if selectedVoiceID == voice.id { selectedVoiceID = "amelia" }
            reload()
        }
    }

    static func sample(for voice: NeuTTSVoice) -> String {
        switch voice.language {
        case "de": return "Hallo, ich bin \(voice.name). So klinge ich, wenn Murmur dir etwas vorliest."
        case "fr": return "Bonjour, je suis \(voice.name). Voici ma voix quand Murmur vous lit un texte."
        case "es": return "Hola, soy \(voice.name). Así sueno cuando Murmur te lee un texto."
        case "it": return "Ciao, sono \(voice.name). Ecco la mia voce quando Murmur ti legge un testo."
        case "pt": return "Olá, eu sou \(voice.name). É assim que eu soo quando o Murmur lê para você."
        case "zh": return "你好，我是\(voice.name)。这是 Murmur 为你朗读时我的声音。"
        case "ja": return "こんにちは、\(voice.name)です。Murmur が読み上げるときの声です。"
        case "ko": return "안녕하세요, 저는 \(voice.name)입니다. Murmur가 읽어 줄 때 이런 목소리예요."
        default: return "Hi, I'm \(voice.name). This is how I sound when Murmur reads to you."
        }
    }
}

struct ReadAloudVoiceSection: View {
    @StateObject private var model = NeuTTSSettingsModel()
    @State private var showingClone = false
    @AppStorage(NeuTTSEngine.speedKey) private var speed = NeuTTSEngine.defaultSpeed

    var body: some View {
        Section {
            Picker("Engine", selection: $model.engine) {
                Text("Kokoro").tag(ReadAloudEngine.kokoro)
                Text("NeuTTS").tag(ReadAloudEngine.neutts)
            }
            .pickerStyle(.segmented)

            if model.engine == .kokoro {
                KokoroVoiceRow()
            } else {
                if model.isDownloaded {
                    voicePicker
                    SpeedSlider(value: $speed)
                    clonedList
                    Button("Clone a Voice…") { showingClone = true }
                } else {
                    downloadRows
                }
            }
        } header: {
            Text("Voice")
        } footer: {
            SettingsFooter {
                Text(footer).font(.caption).foregroundColor(.secondary)
            }
        }
        .sheet(isPresented: $showingClone) {
            CloneVoiceSheet(model: model) { showingClone = false }
        }
        .alert("NeuTTS", isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })) {
            Button("OK") { model.lastError = nil }
        } message: { Text(model.lastError ?? "") }
        .onAppear { model.reload() }
    }

    private var footer: String {
        engineFooter + " Claude Code recaps, OpenClaw and Draft Editing use this voice unless you pick another on their pages."
    }

    private var engineFooter: String {
        switch model.engine {
        case .kokoro:
            return "Kokoro is downloaded under Models. It reads English best. Speed sets how fast it reads (1.15× is the default); try it with the play button."
        case .neutts:
            let fallback = model.isDownloaded ? "" : "Until it's downloaded, Read Aloud keeps using Kokoro. "
            return "NeuTTS runs on this Mac, about 3× faster than Kokoro in our test. NeuTTS speaks at the pace of each voice's recording; Speed plays it faster or slower without changing the pitch (1.15× matches Kokoro). Try it with the play button. \(fallback)NeuTTS Mini 1 is under the NeuTTS Open License 1.1; built-in voices come from FLEURS (CC BY 4.0) and Common Voice (CC0)."
        }
    }

    @ViewBuilder private var downloadRows: some View {
        NeuTTSDownloadRow(model: model)
    }

    private var voicePicker: some View {
        HStack {
            Picker("Voice", selection: $model.selectedVoiceID) {
                if !model.cloned.isEmpty {
                    Section("Your voices") {
                        ForEach(model.cloned) { v in Text("\(v.name) · \(NeuTTSVoiceCatalog.languageName(v.language))").tag(v.id) }
                    }
                }
                ForEach(NeuTTSVoiceCatalog.languages, id: \.code) { lang in
                    let voices = model.builtIn.filter { $0.language == lang.code }
                    if !voices.isEmpty {
                        Section(lang.name) {
                            ForEach(voices) { v in Text(v.name).tag(v.id) }
                        }
                    }
                }
            }
            previewButton(for: (model.cloned + model.builtIn).first { $0.id == model.selectedVoiceID })
        }
    }

    @ViewBuilder private func previewButton(for voice: NeuTTSVoice?) -> some View {
        if let voice {
            Button {
                model.preview(voice)
            } label: {
                Image(systemName: model.previewing == voice.id ? "hourglass" : "play.circle")
            }
            .buttonStyle(.borderless)
            .help("Play a sample")
            .disabled(model.previewing != nil)
        }
    }

    @ViewBuilder private var clonedList: some View {
        ForEach(model.cloned) { voice in
            HStack {
                Image(systemName: "person.wave.2").foregroundColor(.secondary)
                Text(voice.name)
                Text(NeuTTSVoiceCatalog.languageName(voice.language)).font(.caption).foregroundColor(.secondary)
                Spacer()
                previewButton(for: voice)
                Button { model.delete(voice) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Delete this voice")
            }
        }
    }
}

/// Download state for NeuTTS, shown in Read Aloud until it's there and always under Models.
struct NeuTTSDownloadRow: View {
    @ObservedObject var model: NeuTTSSettingsModel
    @ObservedObject private var account = HuggingFaceAccount.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("NeuTTS Mini 1")
                    Text(model.isDownloaded ? (model.canClone ? "Downloaded, with the voice encoder for cloning" : "Downloaded")
                                            : "About 80 MB, from Hugging Face")
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                if case .running = model.download {
                    ProgressView().controlSize(.small)
                } else if !model.isDownloaded {
                    if account.token == nil {
                        Button("Sign In to Hugging Face…") { SettingsNavigator.shared.page = .accounts }
                    } else {
                        Button("Download") { Task { _ = await model.downloadFiles(encoder: false) } }
                            .disabled(account.status.blocksDownload)
                    }
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                }
            }
            switch model.download {
            case .idle: EmptyView()
            case .running(let p): ProgressView(value: p)
            case .failed(let message): Text(message).font(.caption).foregroundColor(.red)
            }
            if !model.isDownloaded, case .noAccess = account.status {
                Text("Accept the model's terms on Hugging Face first (Accounts).").font(.caption).foregroundColor(.orange)
            }
        }
    }
}

/// Kokoro's voice, with a sample. Needs the Kokoro model loaded (Models).
struct KokoroVoiceRow: View {
    @ObservedObject private var models = ModelStateManager.shared
    @AppStorage("kokoroVoice") private var voice = TtsConstants.recommendedVoice
    @AppStorage(KokoroSpeed.key) private var speed = KokoroSpeed.defaultValue
    @State private var testing = false
    @State private var sound: NSSound?

    var body: some View {
        if let tts = models.loadedTtsManager {
            voiceRow(tts)
            SpeedSlider(value: $speed)
        } else {
            missing
        }
    }

    @ViewBuilder private func voiceRow(_ tts: KokoroTtsManager) -> some View {
            HStack {
                Picker("Voice", selection: $voice) {
                    ForEach(TtsConstants.availableVoices, id: \.self) { v in
                        Text(v == TtsConstants.recommendedVoice ? "\(v) (recommended)" : v).tag(v)
                    }
                }
                .onChange(of: voice) { v in Task { try? await tts.setDefaultVoice(v) } }
                Button {
                    testing = true
                    Task {
                        defer { testing = false }
                        if let wav = try? await tts.synthesize(text: "Hello! This is how I sound when Murmur reads to you.", voice: voice, voiceSpeed: Float(KokoroSpeed.current)) {
                            sound?.stop()
                            sound = NSSound(data: wav)
                            sound?.play()
                        }
                    }
                } label: { Image(systemName: testing ? "hourglass" : "play.circle") }
                    .buttonStyle(.borderless)
                    .help("Play a sample")
                    .disabled(testing)
            }
    }

    private var missing: some View {
        HStack {
            Text("Load Kokoro under Models to choose its voice.").foregroundColor(.secondary)
            Spacer()
            Button("Open Models") { SettingsNavigator.shared.page = .models }
        }
    }
}

/// Speaking speed, 0.8× to 1.6×, for one engine.
struct SpeedSlider: View {
    @Binding var value: Double

    var body: some View {
        LabeledContent("Speed") {
            HStack {
                Slider(value: $value, in: 0.8...1.6, step: 0.05)
                Text(String(format: "%.2f×", value)).monospacedDigit().frame(width: 48, alignment: .trailing)
            }
        }
    }
}

// MARK: - Cloning

/// Records the microphone at its own rate, mono, up to `maxSeconds`.
@MainActor
final class VoiceClipRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var seconds: Double = 0
    @Published private(set) var level: Float = 0
    private(set) var samples: [Float] = []
    private(set) var sampleRate = 48000
    private var engine: AVAudioEngine?
    static let maxSeconds = 20.0

    func start() {
        samples = []
        seconds = 0
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        sampleRate = Int(format.sampleRate)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let ch = buffer.floatChannelData?[0] else { return }
            let chunk = Array(UnsafeBufferPointer(start: ch, count: Int(buffer.frameLength)))
            let peak = chunk.map(abs).max() ?? 0
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                self.samples.append(contentsOf: chunk)
                self.seconds = Double(self.samples.count) / Double(self.sampleRate)
                self.level = peak
                if self.seconds >= Self.maxSeconds { self.stop() }
            }
        }
        do {
            try engine.start()
            self.engine = engine
            isRecording = true
        } catch {
            input.removeTap(onBus: 0)
        }
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        isRecording = false
        level = 0
    }

    func load(_ clip: [Float], rate: Int) {
        samples = clip
        sampleRate = rate
        seconds = Double(clip.count) / Double(rate)
    }
}

struct CloneVoiceSheet: View {
    enum Source: String, CaseIterable { case record = "Record", file = "Use a File" }

    @ObservedObject var model: NeuTTSSettingsModel
    let onClose: () -> Void

    @StateObject private var recorder = VoiceClipRecorder()
    @State private var source: Source = .record
    @State private var name = ""
    @State private var language = "en"
    @State private var transcript = NeuTTSVoiceCatalog.recordingPrompt(for: "en")
    @State private var fileName: String?
    @State private var consent = false
    @State private var working: String?
    @State private var result: NeuTTSEngine.CloneResult?
    @State private var error: String?
    @State private var player: AVAudioPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let result {
                done(result)
            } else {
                form
            }
        }
        .frame(width: 560, height: 600)
        .onDisappear { recorder.stop() }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                TextField("Name", text: $name, prompt: Text("e.g. My voice"))
                Picker("Language", selection: $language) {
                    ForEach(NeuTTSVoiceCatalog.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
                .onChange(of: language) { newValue in
                    if source == .record { transcript = NeuTTSVoiceCatalog.recordingPrompt(for: newValue) }
                }
                Picker("Source", selection: $source) {
                    ForEach(Source.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                Section {
                    if source == .record { recordRows } else { fileRows }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(source == .record ? "Read this aloud (you can edit it first)" : "Exactly what is said in the clip")
                        TextEditor(text: $transcript).font(.body).frame(minHeight: 60)
                    }
                } footer: {
                    SettingsFooter {
                        Text("5 to 8 seconds of one person speaking in a quiet room sounds most like them. NeuTTS needs every word of the transcript to match the audio.")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }

                Toggle("This is my voice, or I have the speaker's permission to clone it", isOn: $consent)
                if let error { Text(error).font(.caption).foregroundColor(.red) }
            }
            .formStyle(.grouped)
            HStack {
                if let working { ProgressView().controlSize(.small); Text(working).font(.caption).foregroundColor(.secondary) }
                Spacer()
                Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
                Button("Create Voice") { Task { await create() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
            }
            .padding()
        }
    }

    private var canCreate: Bool {
        working == nil && consent && !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && recorder.seconds >= 2 && !recorder.isRecording
    }

    @ViewBuilder private var recordRows: some View {
        HStack(spacing: 12) {
            Button {
                recorder.isRecording ? recorder.stop() : recorder.start()
            } label: {
                Label(recorder.isRecording ? "Stop" : (recorder.seconds > 0 ? "Record Again" : "Record"),
                      systemImage: recorder.isRecording ? "stop.circle.fill" : "record.circle")
            }
            ProgressView(value: Double(min(recorder.level * 3, 1))).frame(width: 80)
            Text(String(format: "%.1f s", recorder.seconds)).monospacedDigit().foregroundColor(.secondary)
            Spacer()
            playButton
        }
    }

    @ViewBuilder private var fileRows: some View {
        HStack {
            Button("Choose Audio File…", action: chooseFile)
            Text(fileName.map { "\($0) · \(String(format: "%.1f s", recorder.seconds))" } ?? "WAV, M4A, MP3 or AIFF")
                .font(.caption).foregroundColor(.secondary)
            Spacer()
            playButton
        }
        if fileName != nil {
            Button("Fill Transcript with Parakeet") { Task { await transcribeClip() } }
                .disabled(working != nil)
        }
    }

    @ViewBuilder private var playButton: some View {
        if recorder.seconds > 0 && !recorder.isRecording {
            Button {
                player = try? AVAudioPlayer(data: WAVEncoder.pcm16(recorder.samples, sampleRate: recorder.sampleRate))
                player?.play()
            } label: { Image(systemName: "play.circle") }
                .buttonStyle(.borderless)
                .help("Listen to the clip")
        }
    }

    private func done(_ result: NeuTTSEngine.CloneResult) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("\(result.voice.name) is ready", systemImage: "checkmark.circle.fill")
                .font(.title2).foregroundColor(.green)
            if result.warnings.isEmpty {
                Text("NeuTTS found no problems with the recording.")
            } else {
                Text("NeuTTS made the voice, with these notes:").fontWeight(.medium)
                ForEach(result.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.callout) }
                Text("If it doesn't sound right, delete it and record again.").font(.caption).foregroundColor(.secondary)
            }
            HStack {
                Button("Play a Sample") { model.preview(result.voice) }
                Button("Use This Voice") { model.selectedVoiceID = result.voice.id; onClose() }
                    .keyboardShortcut(.defaultAction)
                Spacer()
                Button("Close", action: onClose)
            }
            Spacer()
        }
        .padding(24)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let (clip, rate) = try Self.readMono(url)
            recorder.load(clip, rate: rate)
            fileName = url.lastPathComponent
            transcript = ""
            error = nil
        } catch {
            self.error = "Couldn't read that file: \(error.localizedDescription)"
        }
    }

    /// The file's first channel at its own sample rate (NeuTTS takes 8 to 192 kHz).
    static func readMono(_ url: URL) throws -> ([Float], Int) {
        let file = try AVAudioFile(forReading: url)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: file.processingFormat.sampleRate,
                                   channels: file.processingFormat.channelCount, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let clip = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        return (clip, Int(format.sampleRate))
    }

    private func transcribeClip() async {
        guard let parakeet = ModelStateManager.shared.loadedParakeetTranscriber else {
            error = "Load a Parakeet model under Models first, or type the transcript."
            return
        }
        working = "Transcribing…"
        defer { working = nil }
        let wav = WAVEncoder.pcm16(recorder.samples, sampleRate: recorder.sampleRate)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-clone-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            try wav.write(to: tmp)
            let mono16k = try TranscriptionPipeline.loadMono16k(url: tmp)
            transcript = try await TranscriptionEngineGate.shared.run { try await parakeet.transcribe(audioSamples: mono16k) }
        } catch {
            self.error = "Transcription failed: \(error.localizedDescription)"
        }
    }

    private func create() async {
        error = nil
        if !NeuTTSEngine.canClone {
            working = "Downloading the voice encoder (about 50 MB)…"
            guard await model.downloadFiles(encoder: true) else {
                working = nil
                if case .failed(let m) = model.download { error = m }
                return
            }
        }
        working = "Creating the voice…"
        defer { working = nil }
        do {
            result = try await NeuTTSEngine.shared.clone(
                samples: recorder.samples, sampleRate: recorder.sampleRate,
                name: name.trimmingCharacters(in: .whitespaces),
                transcript: transcript.trimmingCharacters(in: .whitespacesAndNewlines), language: language
            )
            model.reload()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
