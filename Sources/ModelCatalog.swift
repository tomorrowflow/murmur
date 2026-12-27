import Foundation
import FluidAudio
import SharedModels

/// Every model Murmur can download, with what a person needs to choose one.
struct ModelEntry: Identifiable {
    enum Kind {
        case parakeet(ParakeetVersion)
        case whisper(ModelInfo)
        case nemotron, kokoro, neutts
    }

    let id: String
    let kind: Kind
    let name: String
    let maker: String
    /// One sentence: what it is.
    let summary: String
    /// When to pick it.
    let useWhen: String
    let languages: String
    let speed: String
    /// Download size, also the scale for the progress bar's megabytes.
    let bytes: Int64
    let link: URL
    var badge: String?
}

enum ModelCatalog {
    static let speech: [ModelEntry] = [
        ModelEntry(
            id: ParakeetVersion.v2.rawValue, kind: .parakeet(.v2), name: "Parakeet v2", maker: "NVIDIA, converted by FluidAudio",
            summary: "NVIDIA's English speech recognition, running on the Neural Engine.",
            useWhen: "You dictate in English. The fastest and most accurate choice for English.",
            languages: "English", speed: "Fastest", bytes: 445_000_000,
            link: URL(string: "https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v2-coreml")!,
            badge: "Best for English"),
        ModelEntry(
            id: ParakeetVersion.v3.rawValue, kind: .parakeet(.v3), name: "Parakeet v3", maker: "NVIDIA, converted by FluidAudio",
            summary: "The multilingual Parakeet: 25 European languages, detected automatically.",
            useWhen: "You dictate in German or another European language, or switch between languages.",
            languages: "25 European languages", speed: "Fastest", bytes: 460_000_000,
            link: URL(string: "https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml")!,
            badge: "Best for European languages"),
    ] + ModelData.availableModels.map(whisper)

    private static func whisper(_ model: ModelInfo) -> ModelEntry {
        let link = URL(string: "https://huggingface.co/argmaxinc/whisperkit-coreml/tree/main/\(model.whisperKitModelName)")!
        switch model.name {
        case "distil-large-v3":
            return ModelEntry(
                id: model.name, kind: .whisper(model), name: "Whisper Distil Large v3", maker: "OpenAI and Hugging Face, via WhisperKit",
                summary: "A smaller, faster Whisper trained for English.",
                useWhen: "You prefer Whisper's punctuation for English. Parakeet v2 is faster.",
                languages: "English", speed: "Medium", bytes: 1_515_000_000, link: link)
        case "large-v3-turbo":
            return ModelEntry(
                id: model.name, kind: .whisper(model), name: "Whisper Large v3 Turbo", maker: "OpenAI, via WhisperKit",
                summary: "Whisper with a lighter decoder: close to Large v3, several times faster.",
                useWhen: "You need a language Parakeet doesn't cover, such as Japanese, Chinese or Korean, or want to set the language yourself (Dictation).",
                languages: "99 languages", speed: "Medium", bytes: 1_638_000_000, link: link,
                badge: "Best for other languages")
        case "large-v3":
            return ModelEntry(
                id: model.name, kind: .whisper(model), name: "Whisper Large v3", maker: "OpenAI, via WhisperKit",
                summary: "The full Whisper model.",
                useWhen: "Large v3 Turbo struggles with your language or accent. It's the slowest model here.",
                languages: "99 languages", speed: "Slow", bytes: 1_620_000_000, link: link)
        default:
            return ModelEntry(
                id: model.name, kind: .whisper(model), name: model.displayName, maker: "OpenAI, via WhisperKit",
                summary: "A tiny Whisper for testing Murmur. Only in debug builds.",
                useWhen: "You're developing Murmur.",
                languages: "99 languages", speed: "Fastest", bytes: 77_000_000, link: link)
        }
    }

    static let nemotron = ModelEntry(
        id: "nemotron", kind: .nemotron, name: "Nemotron Streaming", maker: "NVIDIA, converted by FluidAudio",
        summary: "Transcribes while you speak, for the live text in the recording overlay.",
        useWhen: "You turn on live text (Dictation). It's only for the preview: what gets pasted still comes from your speech model.",
        languages: "English", speed: "Live", bytes: 600_000_000,
        link: URL(string: "https://huggingface.co/FluidInference/nemotron-speech-streaming-en-0.6b-coreml")!)

    static let kokoro = ModelEntry(
        id: "kokoro", kind: .kokoro, name: "Kokoro", maker: "hexgrad, converted by FluidAudio",
        summary: "A small, natural-sounding voice for Read Aloud, Claude Code recaps and OpenClaw.",
        useWhen: "You want Read Aloud in English. It's the default voice engine.",
        languages: "English", speed: "Fast", bytes: 780_000_000,
        link: URL(string: "https://huggingface.co/FluidInference/kokoro-82m-coreml")!)

    static let neutts = ModelEntry(
        id: "neutts", kind: .neutts, name: "NeuTTS Mini 1", maker: "Neuphonic",
        summary: "A voice engine with 22 voices in 9 languages that can clone a voice from a short recording.",
        useWhen: "You want Read Aloud in German or another language, or in your own voice. Needs a Hugging Face sign-in (Accounts).",
        languages: "9 languages", speed: "Fast", bytes: 80_000_000,
        link: URL(string: "https://huggingface.co/neuphonic/neutts-mini-1")!)
}

extension URL {
    var hasContent: Bool { FileManager.default.fileExists(atPath: path) }

    /// Bytes used on disk by this folder and everything in it.
    var diskSize: Int64 {
        guard let items = FileManager.default.enumerator(at: self, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        return items.compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize } }
            .reduce(0) { $0 + Int64($1) }
    }
}
