import Foundation
import FluidAudio

/// Available Parakeet model versions
public enum ParakeetVersion: String, CaseIterable {
    case v2 = "parakeet-v2"
    case v3 = "parakeet-v3"

    public var displayName: String {
        switch self {
        case .v2:
            return "Parakeet v2"
        case .v3:
            return "Parakeet v3"
        }
    }

    /// Where FluidAudio keeps this version: Documents/FluidAudio/<repo folder>, e.g. parakeet-tdt-0.6b-v3.
    public var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FluidAudio")
            .appendingPathComponent(repo.folderName)
    }

    private var repo: Repo { self == .v2 ? .parakeetV2 : .parakeet }

    public var isDownloaded: Bool { AsrModels.modelsExist(at: folder, version: asrModelVersion) }

    /// Convert to FluidAudio's AsrModelVersion
    var asrModelVersion: AsrModelVersion {
        switch self {
        case .v2:
            return .v2
        case .v3:
            return .v3
        }
    }
}

/// Loading state for Parakeet models
public enum ParakeetLoadingState: Equatable {
    case notDownloaded
    case downloading
    case downloaded
    case loading
    case loaded
}

/// Wrapper for FluidAudio Parakeet transcription
public class ParakeetTranscriber {

    public enum TranscriptionError: Error, LocalizedError {
        case modelNotLoaded
        case transcriptionFailed(String)
        case loadingFailed(String)

        public var errorDescription: String? {
            switch self {
            case .modelNotLoaded:
                return "Parakeet model not loaded"
            case .transcriptionFailed(let message):
                return "Transcription failed: \(message)"
            case .loadingFailed(let message):
                return "Model loading failed: \(message)"
            }
        }
    }

    private var asrManager: AsrManager?
    private(set) public var loadedVersion: ParakeetVersion?
    private(set) public var loadingState: ParakeetLoadingState = .notDownloaded

    public init() {}

    /// Load a Parakeet model
    /// - Parameter version: The version of the model to load
    public func loadModel(version: ParakeetVersion, progress: DownloadUtils.ProgressHandler? = nil) async throws {
        loadingState = .downloading
        print("Loading Parakeet model: \(version.displayName)")

        do {
            // Create an AsrManager instance
            let manager = AsrManager()

            loadingState = .loading

            // Load the models - FluidAudio will download them automatically if needed
            // Use the Documents directory for model storage
            let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            let modelsDirectory = documentsPath
                .appendingPathComponent("FluidAudio")
                .appendingPathComponent("models")

            // Ensure the directory exists
            try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)

            // Load ASR models (will download if not present)
            let asrModels = try await AsrModels.load(
                from: modelsDirectory,
                version: version.asrModelVersion,
                progressHandler: progress
            )

            // Load ASR models into the manager
            try await manager.loadModels(asrModels)

            asrManager = manager
            loadedVersion = version
            loadingState = .loaded
            print("Parakeet model loaded successfully: \(version.displayName)")

        } catch {
            loadingState = .notDownloaded
            loadedVersion = nil
            print("Failed to load Parakeet model: \(error)")
            throw TranscriptionError.loadingFailed(error.localizedDescription)
        }
    }

    /// Transcribe audio samples
    /// - Parameter audioSamples: Float array of audio samples at 16kHz mono
    /// - Returns: Transcribed text
    /// - Parameter vocabulary: Dictionary words to listen for (see `VocabularyBooster`); empty skips it.
    public func transcribe(audioSamples: [Float], vocabulary: [VocabularyBooster.Term] = []) async throws -> String {
        guard let manager = asrManager else {
            throw TranscriptionError.modelNotLoaded
        }

        do {
            print("Transcribing \(audioSamples.count) samples with Parakeet...")
            let result = try await manager.transcribe(audioSamples)
            var text = result.text
            if !vocabulary.isEmpty, let timings = result.tokenTimings {
                text = await VocabularyBooster.shared.rescore(
                    transcript: text, tokenTimings: timings, samples: audioSamples, terms: vocabulary)
            }
            print("Parakeet transcription complete: \(text)")
            return text
        } catch {
            throw TranscriptionError.transcriptionFailed(error.localizedDescription)
        }
    }

    /// A plain transcript for internal checks: no dictionary boost and no log lines.
    /// Nil when v3 (the multilingual model) isn't loaded or the call fails.
    public func multilingualTranscript(of audioSamples: [Float]) async -> String? {
        guard loadedVersion == .v3, let manager = asrManager else { return nil }
        return try? await manager.transcribe(audioSamples).text
    }

    /// Check if a model is loaded and ready
    public var isReady: Bool {
        return asrManager != nil && loadingState == .loaded
    }

    /// Unload the current model to free memory
    public func unloadModel() {
        asrManager = nil
        loadedVersion = nil
        loadingState = .notDownloaded
        print("Parakeet model unloaded")
    }
}
