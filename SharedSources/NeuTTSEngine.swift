import Foundation
import NeuTTS
import NeuTTSModels

public enum NeuTTSError: LocalizedError {
    case notDownloaded, encoderMissing, voiceFileMissing(String), failed(String)

    public var errorDescription: String? {
        switch self {
        case .notDownloaded: return "NeuTTS isn't downloaded yet. Download it in Settings → Models."
        case .encoderMissing: return "Cloning needs the voice encoder. Download it first."
        case .voiceFileMissing(let name): return "The voice file for \(name) is missing."
        case .failed(let message): return message
        }
    }
}

/// Owns the NeuTTS model and its open voices. NeuTTS runs one call at a time per model, which the actor gives us.
public actor NeuTTSEngine {
    public static let shared = NeuTTSEngine()
    public static let sampleRate = Int(NEUTTS_SAMPLE_RATE)

    private var model: OpaquePointer?
    private var openVoices: [String: OpaquePointer] = [:]

    // MARK: Files

    public static let rootFolder = URL.applicationSupportDirectory.appendingPathComponent("Murmur/NeuTTS", isDirectory: true)
    public static let modelsFolder = rootFolder.appendingPathComponent("models", isDirectory: true)
    public static let clonedFolder = rootFolder.appendingPathComponent("voices", isDirectory: true)
    private static let clonedIndex = clonedFolder.appendingPathComponent("voices.json")

    public static let tokenKey = "neutts.hfToken"
    public static let voiceKey = "neutts.voice"
    public static let speedKey = "neutts.speed"
    public static let defaultSpeed: Double = 1.15

    /// How much faster than its natural pace NeuTTS speaks, applied after synthesis.
    /// The default matches the 1.15× Kokoro reads at.
    public static var speed: Double {
        let stored = UserDefaults.standard.object(forKey: speedKey) as? Double ?? defaultSpeed
        return min(max(stored, 0.8), 1.6)
    }

    public static func models(token: String? = nil) -> NeuTTSModels {
        NeuTTSModels(source: NeuTTSModels.huggingFace(), token: token, folder: modelsFolder)
    }

    /// A small file of the gated repo: whether a token may read it tells whether its terms are accepted.
    public static var accessCheckURL: URL { NeuTTSModels.huggingFace().appendingPathComponent("SHA256SUMS") }

    public static var isDownloaded: Bool { models().isReady }
    public static var canClone: Bool { FileManager.default.fileExists(atPath: models().voiceEncoder.path) }

    /// The voices that ship with NeuTTS: copied into the app by build.sh, or read from the submodule in dev builds.
    public static var builtInFolder: URL? {
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("NeuTTSVoices", isDirectory: true)
        let dev = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ThirdParty/neutts/neutts/voices", isDirectory: true)
        return [bundled, dev].compactMap { $0 }.first {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("voices.json").path)
        }
    }

    public static func builtInVoices() -> [NeuTTSVoice] {
        guard let folder = builtInFolder,
              let data = try? Data(contentsOf: folder.appendingPathComponent("voices.json")) else { return [] }
        let voices = (try? NeuTTSVoiceCatalog.parseBuiltIn(data)) ?? []
        // Japanese needs a separate 107 MB dictionary beside the model; without it those voices can't speak.
        let hasJapanese = FileManager.default.fileExists(atPath: modelsFolder.appendingPathComponent("japanese").path)
        return hasJapanese ? voices : voices.filter { $0.language != "ja" }
    }

    public static func clonedVoices() -> [NeuTTSVoice] {
        guard let data = try? Data(contentsOf: clonedIndex) else { return [] }
        return (try? JSONDecoder().decode([NeuTTSVoice].self, from: data)) ?? []
    }

    private static func saveCloned(_ voices: [NeuTTSVoice]) throws {
        try FileManager.default.createDirectory(at: clonedFolder, withIntermediateDirectories: true)
        try JSONEncoder().encode(voices).write(to: clonedIndex, options: .atomic)
    }

    public static func allVoices() -> [NeuTTSVoice] { clonedVoices() + builtInVoices() }

    public static func fileURL(for voice: NeuTTSVoice) -> URL? {
        switch voice.origin {
        case .builtIn: return builtInFolder?.appendingPathComponent(voice.fileName)
        case .cloned: return clonedFolder.appendingPathComponent(voice.fileName)
        }
    }

    /// The voice picked in settings, falling back to Amelia (English).
    public static var selectedVoice: NeuTTSVoice? {
        let all = allVoices()
        let id = UserDefaults.standard.string(forKey: voiceKey) ?? "amelia"
        return all.first { $0.id == id } ?? all.first { $0.id == "amelia" } ?? all.first
    }

    // MARK: Speaking

    private func openModel() throws -> OpaquePointer {
        if let model { return model }
        let files = Self.models()
        guard files.isReady else { throw NeuTTSError.notDownloaded }
        var options = neutts_options_default()
        // Measured on this project's Mac: the CPU alone was faster than with the Neural Engine.
        options.neural_engine = Int32(NEUTTS_NEURAL_ENGINE_OFF.rawValue)
        options.telemetry = 0
        let dataDir = Bundle(identifier: "com.neuphonic.NeuTTS")?.path(forResource: "neutts-data", ofType: nil)
        var out: OpaquePointer?
        let status: neutts_status = Self.withOptionalCString(dataDir) { dir in
            options.data_dir = dir
            return neutts_model_open(files.backbone.path, files.decoder.path, &options, &out)
        }
        try Self.check(status)
        model = out
        return out!
    }

    private func openVoice(_ voice: NeuTTSVoice, model: OpaquePointer) throws -> OpaquePointer {
        if let v = openVoices[voice.id] { return v }
        guard let url = Self.fileURL(for: voice), FileManager.default.fileExists(atPath: url.path) else {
            throw NeuTTSError.voiceFileMissing(voice.name)
        }
        var out: OpaquePointer?
        try Self.check(neutts_voice_open(model, url.path, voice.transcript, voice.language, &out))
        openVoices[voice.id] = out
        return out!
    }

    /// 24 kHz mono samples. Text longer than one call allows is spoken in sentence-sized pieces.
    public func synthesize(_ text: String, voice: NeuTTSVoice) throws -> [Float] {
        let model = try openModel()
        let v = try openVoice(voice, model: model)
        var samples: [Float] = []
        for piece in Self.pieces(of: text) {
            var audio: OpaquePointer?
            try Self.check(neutts_synthesize(model, v, piece, voice.language, 0, &audio))
            defer { neutts_audio_free(audio) }
            var n = 0
            if let p = neutts_audio_samples(audio, &n) { samples.append(contentsOf: UnsafeBufferPointer(start: p, count: n)) }
        }
        return samples
    }

    /// - Parameter pace: relative to the Speed setting; 1 speaks at that speed.
    public func synthesizeWAV(_ text: String, voice: NeuTTSVoice, pace: Double = 1) throws -> Data {
        let samples = SpeechTempo.stretch(try synthesize(text, voice: voice), sampleRate: Self.sampleRate, rate: Float(Self.speed * pace))
        return WAVEncoder.pcm16(samples, sampleRate: Self.sampleRate)
    }

    /// One NeuTTS call speaks at most 30 s, so split at sentences and keep pieces well under that.
    public static func pieces(of text: String, maxCharacters: Int = 300) -> [String] {
        let sentences = SmartSentenceSplitter.splitIntoSentences(text, minWordsPerSentence: 1)
        var pieces: [String] = []
        var current = ""
        for sentence in sentences {
            for part in splitLong(sentence, maxCharacters) {
                if !current.isEmpty && current.count + part.count + 1 > maxCharacters {
                    pieces.append(current)
                    current = ""
                }
                current = current.isEmpty ? part : current + " " + part
            }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces.isEmpty && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [text] : pieces
    }

    private static func splitLong(_ sentence: String, _ max: Int) -> [String] {
        guard sentence.count > max else { return [sentence] }
        var parts: [String] = []
        var current = ""
        for word in sentence.split(separator: " ") {
            if current.count + word.count + 1 > max, !current.isEmpty { parts.append(current); current = "" }
            current = current.isEmpty ? String(word) : current + " " + word
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    // MARK: Cloning

    public struct CloneResult {
        public let voice: NeuTTSVoice
        public let warnings: [String]
    }

    /// Makes a voice from a recording and saves it with the cloned voices.
    public func clone(samples: [Float], sampleRate: Int, name: String, transcript: String, language: String) throws -> CloneResult {
        let encoder = Self.models().voiceEncoder
        guard FileManager.default.fileExists(atPath: encoder.path) else { throw NeuTTSError.encoderMissing }
        let model = try openModel()
        try FileManager.default.createDirectory(at: Self.clonedFolder, withIntermediateDirectories: true)
        let voice = NeuTTSVoice.newClone(name: name, language: language, transcript: transcript)
        let out = Self.clonedFolder.appendingPathComponent(voice.fileName)
        var warnings: UInt32 = 0
        try Self.check(neutts_voice_create_ex(model, encoder.path, samples, samples.count, Int32(sampleRate),
                                              transcript, language, out.path, &warnings))
        try Self.saveCloned(Self.clonedVoices() + [voice])
        return CloneResult(voice: voice, warnings: Self.describe(warnings))
    }

    public func deleteClone(_ voice: NeuTTSVoice) throws {
        guard voice.origin == .cloned else { return }
        if let v = openVoices.removeValue(forKey: voice.id) { neutts_voice_close(v) }
        try? FileManager.default.removeItem(at: Self.clonedFolder.appendingPathComponent(voice.fileName))
        try Self.saveCloned(Self.clonedVoices().filter { $0.id != voice.id })
    }

    public func rename(_ voice: NeuTTSVoice, to name: String) throws {
        var all = Self.clonedVoices()
        guard let i = all.firstIndex(where: { $0.id == voice.id }) else { return }
        all[i].name = name
        try Self.saveCloned(all)
    }

    /// Bits from neutts.h's NEUTTS_VOICE_WARN_*. Hard-coded because Swift doesn't import shift-expression macros.
    public static func describe(_ bits: UInt32) -> [String] {
        let table: [(UInt32, String)] = [
            (1 << 0, "Under 3 seconds of speech, so the voice is less like the speaker."),
            (1 << 1, "Over 15 seconds of speech, so every sentence takes longer."),
            (1 << 2, "There may be a sound just before the first word or after the last."),
            (1 << 3, "Some word timings may be off."),
            (1 << 4, "The transcript doesn't seem to match what's said."),
            (1 << 5, "Steady background noise, which the voice will have too."),
            (1 << 6, "Phone-call sound quality, which the voice will have too."),
            (1 << 7, "A lot of echo, which the voice will have too."),
        ]
        return table.filter { bits & $0.0 != 0 }.map(\.1)
    }

    /// Where the linked NeuTTS build would send usage reports. build.sh builds it with none, so this is "".
    public static var telemetryURL: String { neutts_telemetry_url().map { String(cString: $0) } ?? "" }
    /// Whether reporting is allowed by the build default and the environment (NEUTTS_TELEMETRY / DO_NOT_TRACK).
    public static var telemetryEnabled: Bool { neutts_telemetry_enabled() != 0 }

    // MARK: C helpers

    private static func check(_ status: neutts_status) throws {
        guard status != NEUTTS_OK else { return }
        let message = neutts_last_error().map { String(cString: $0) } ?? "NeuTTS error \(status.rawValue)"
        throw NeuTTSError.failed(message)
    }

    private static func withOptionalCString<R>(_ s: String?, _ body: (UnsafePointer<CChar>?) -> R) -> R {
        guard let s else { return body(nil) }
        return s.withCString { body($0) }
    }
}

