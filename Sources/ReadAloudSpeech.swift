import Foundation
import SharedModels

/// Which engine Read Aloud speaks with.
enum ReadAloudEngine: String, CaseIterable {
    case kokoro, neutts

    static let defaultsKey = "readAloud.engine"
    static var current: ReadAloudEngine {
        ReadAloudEngine(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .kokoro
    }
}

/// The features that speak, each of which can have its own voice.
enum SpeakingFeature: String, CaseIterable, Identifiable {
    case readAloud, recaps, openClaw, draftEditing

    var id: String { rawValue }
    var title: String {
        switch self {
        case .readAloud: return "Read Aloud"
        case .recaps: return "Claude Code recaps"
        case .openClaw: return "OpenClaw answers"
        case .draftEditing: return "Draft Editing"
        }
    }

    /// "kokoro:<voice>" or "neutts:<voice id>"; empty follows Read Aloud's voice.
    var voiceKey: String { "voice.\(rawValue)" }
}

/// An engine and one of its voices.
struct SpeechVoice: Equatable, Hashable {
    let engine: ReadAloudEngine
    let id: String

    init(engine: ReadAloudEngine, id: String) {
        self.engine = engine
        self.id = id
    }

    /// Parses "kokoro:af_heart" / "neutts:amelia".
    init?(stored: String) {
        let parts = stored.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let engine = ReadAloudEngine(rawValue: parts[0]), !parts[1].isEmpty else { return nil }
        self.init(engine: engine, id: parts[1])
    }

    var stored: String { "\(engine.rawValue):\(id)" }

    /// Read Aloud's voice: its engine with that engine's chosen voice.
    static var readAloud: SpeechVoice {
        switch ReadAloudEngine.current {
        case .neutts: return SpeechVoice(engine: .neutts, id: NeuTTSEngine.selectedVoice?.id ?? "amelia")
        case .kokoro: return SpeechVoice(engine: .kokoro, id: UserDefaults.standard.string(forKey: "kokoroVoice") ?? "af_heart")
        }
    }

    static func current(for feature: SpeakingFeature) -> SpeechVoice {
        guard feature != .readAloud,
              let stored = UserDefaults.standard.string(forKey: feature.voiceKey),
              let voice = SpeechVoice(stored: stored) else { return .readAloud }
        return voice
    }
}

/// The single entry point for speech, whichever engine and voice the feature uses.
enum ReadAloudSpeech {
    /// WAV data for `text` in `feature`'s voice, or nil when no engine is available.
    /// NeuTTS falls back to Kokoro if its model isn't downloaded, so speaking keeps working.
    static func synthesize(_ text: String, for feature: SpeakingFeature = .readAloud, kokoroSpeed: Float = 1.0) async throws -> Data? {
        try await synthesize(text, voice: .current(for: feature), kokoroSpeed: kokoroSpeed)
    }

    static func synthesize(_ text: String, voice: SpeechVoice, kokoroSpeed: Float = 1.0) async throws -> Data? {
        if voice.engine == .neutts, NeuTTSEngine.isDownloaded,
           let neuVoice = NeuTTSEngine.allVoices().first(where: { $0.id == voice.id }) ?? NeuTTSEngine.selectedVoice {
            return try await NeuTTSEngine.shared.synthesizeWAV(text, voice: neuVoice)
        }
        if voice.engine == .neutts { NSLog("Speech: NeuTTS voice \(voice.id) not ready, using Kokoro") }
        let kokoro = await MainActor.run { ModelStateManager.shared.loadedTtsManager }
        let kokoroVoice = voice.engine == .kokoro ? voice.id : nil
        return try await kokoro?.synthesize(text: text, voice: kokoroVoice, voiceSpeed: kokoroSpeed)
    }

    static var isAvailable: Bool {
        get async {
            if ReadAloudEngine.current == .neutts, NeuTTSEngine.isDownloaded { return true }
            return await MainActor.run { ModelStateManager.shared.loadedTtsManager != nil }
        }
    }
}
