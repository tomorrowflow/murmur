import Foundation

/// A WhisperKit model folder in argmaxinc/whisperkit-coreml. Descriptions live in ModelCatalog.
struct ModelInfo {
    let name: String
    let displayName: String
    let whisperKitModelName: String
}

struct ModelData {
    static let availableModels: [ModelInfo] = {
        var models = [
            ModelInfo(name: "large-v3-turbo", displayName: "Large v3 Turbo", whisperKitModelName: "openai_whisper-large-v3-v20240930_turbo"),
            ModelInfo(name: "distil-large-v3", displayName: "Distil Large v3", whisperKitModelName: "distil-whisper_distil-large-v3"),
            ModelInfo(name: "large-v3", displayName: "Large v3", whisperKitModelName: "openai_whisper-large-v3-v20240930"),
        ]
        #if DEBUG
        models.append(ModelInfo(name: "tiny-test", displayName: "Whisper Tiny (test)", whisperKitModelName: "openai_whisper-tiny"))
        #endif
        return models
    }()
}
