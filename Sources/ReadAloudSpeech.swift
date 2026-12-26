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

/// Read Aloud's single entry point for speech, whichever engine is selected.
enum ReadAloudSpeech {
    /// WAV data for `text`, or nil when no engine is available.
    /// NeuTTS falls back to Kokoro if its model isn't downloaded, so Read Aloud keeps working.
    static func synthesize(_ text: String, kokoroSpeed: Float = 1.0) async throws -> Data? {
        if ReadAloudEngine.current == .neutts, NeuTTSEngine.isDownloaded, let voice = NeuTTSEngine.selectedVoice {
            return try await NeuTTSEngine.shared.synthesizeWAV(text, voice: voice)
        }
        if ReadAloudEngine.current == .neutts { NSLog("ReadAloud: NeuTTS selected but not ready, using Kokoro") }
        let kokoro = await MainActor.run { ModelStateManager.shared.loadedTtsManager }
        return try await kokoro?.synthesize(text: text, voiceSpeed: kokoroSpeed)
    }

    static var isAvailable: Bool {
        get async {
            if ReadAloudEngine.current == .neutts, NeuTTSEngine.isDownloaded { return true }
            return await MainActor.run { ModelStateManager.shared.loadedTtsManager != nil }
        }
    }
}
