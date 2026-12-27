import Foundation
import SwiftUI
import WhisperKit
import SharedModels
import FluidAudio

/// Transcription engine selection
public enum TranscriptionEngine: String, CaseIterable {
    case whisperKit = "whisperKit"
    case parakeet = "parakeet"

    public var displayName: String {
        switch self {
        case .whisperKit:
            return "WhisperKit"
        case .parakeet:
            return "Parakeet"
        }
    }

    public var description: String {
        switch self {
        case .whisperKit:
            return "On-device transcription by Argmax"
        case .parakeet:
            return "Fast & accurate by FluidAudio"
        }
    }
}

@MainActor
class ModelStateManager: ObservableObject {
    static let shared = ModelStateManager()

    enum ModelLoadingState: Equatable {
        case notDownloaded
        case downloading(progress: Double)
        case validating
        case downloaded
        case loading
        case loaded
    }

    // MARK: - Engine Selection
    @Published var selectedEngine: TranscriptionEngine = .whisperKit {
        didSet {
            UserDefaults.standard.set(selectedEngine.rawValue, forKey: "selectedTranscriptionEngine")
        }
    }

    // MARK: - Parakeet State
    @Published var loadedParakeetTranscriber: ParakeetTranscriber? = nil
    @Published var parakeetVersion: ParakeetVersion = .v2 {
        didSet {
            UserDefaults.standard.set(parakeetVersion.rawValue, forKey: "selectedParakeetVersion")
        }
    }
    @Published var parakeetLoadingState: ParakeetLoadingState = .notDownloaded
    private var currentParakeetLoadingTask: Task<Void, Never>? = nil

    // MARK: - Kokoro TTS State
    @Published var kokoroLoadingState: ParakeetLoadingState = .notDownloaded
    @Published var loadedTtsManager: KokoroTtsManager? = nil
    private var currentKokoroLoadingTask: Task<Void, Never>? = nil

    // MARK: - WhisperKit State
    @Published var downloadedModels: Set<String> = []
    @Published var isCheckingModels = true  // Start as true to prevent flash
    @Published var selectedModel: String? = nil {
        didSet {
            // Persist the selected model to UserDefaults
            if let model = selectedModel {
                UserDefaults.standard.set(model, forKey: "selectedWhisperModel")
            } else {
                UserDefaults.standard.removeObject(forKey: "selectedWhisperModel")
            }
        }
    }
    @Published var modelLoadingStates: [String: ModelLoadingState] = [:]

    // MARK: - Downloads
    /// Progress of running downloads, by ModelEntry id.
    @Published private(set) var meters: [String: DownloadMeter] = [:]
    /// The last failed download or load, by ModelEntry id, until the next attempt.
    @Published private(set) var failures: [String: String] = [:]

    private func startMeter(_ id: String, bytes: Int64) {
        failures[id] = nil
        meters[id] = DownloadMeter(totalBytes: bytes)
    }

    /// A FluidAudio progress handler that feeds the meter for `id` on the main actor.
    private func fluidProgress(_ id: String) -> DownloadUtils.ProgressHandler {
        { progress in Task { @MainActor in ModelStateManager.shared.meters[id]?.apply(progress) } }
    }

    private func finishMeter(_ id: String, error: Error? = nil) {
        meters[id] = nil
        if let error, !(error is CancellationError) { failures[id] = error.localizedDescription }
    }
    @Published var loadedWhisperKit: WhisperKit? = nil
    private var currentLoadingTask: Task<WhisperKit?, Never>? = nil

    private init() {
        // Restore the selected engine from UserDefaults
        if let engineRaw = UserDefaults.standard.string(forKey: "selectedTranscriptionEngine"),
           let engine = TranscriptionEngine(rawValue: engineRaw) {
            self.selectedEngine = engine
        }

        // Restore the selected Parakeet version from UserDefaults
        if let versionRaw = UserDefaults.standard.string(forKey: "selectedParakeetVersion"),
           let version = ParakeetVersion(rawValue: versionRaw) {
            self.parakeetVersion = version
        }

        // Restore the selected WhisperKit model from UserDefaults
        self.selectedModel = UserDefaults.standard.string(forKey: "selectedWhisperModel")
    }
    
    /// Parakeet versions present on disk. Cached because the settings view
    /// asked the filesystem for this from inside `body`, which re-evaluates
    /// many times a second while a download is running.
    @Published private(set) var downloadedParakeetVersions: Set<ParakeetVersion> = []

    func refreshParakeetDownloadState() {
        let found = Set(ParakeetVersion.allCases.filter(\.isDownloaded))
        if found != downloadedParakeetVersions { downloadedParakeetVersions = found }
    }

    /// Serializes the expensive "load it to see if it's complete" validation.
    private static let validationGate = AsyncSemaphore(value: 1)

    func checkDownloadedModels() async {
        refreshParakeetDownloadState()
        // Don't reset to empty - keep existing state until check completes
        var newDownloadedModels: Set<String> = []
        let modelManager = WhisperModelManager.shared
        
        // Process each model in parallel for faster checking
        await withTaskGroup(of: (String, Bool).self) { group in
            for model in ModelData.availableModels {
                let whisperKitModelName = model.whisperKitModelName
                let modelPath = getModelPath(for: whisperKitModelName)
                
                group.addTask {
                    // First check if directory exists
                    if !FileManager.default.fileExists(atPath: modelPath.path) {
                        return (model.name, false)
                    }
                    
                    // Check if we have metadata marking it as complete
                    if modelManager.isModelDownloaded(whisperKitModelName) {
                        // Trust our metadata if it says complete
                        return (model.name, true)
                    }
                    
                    // Try to load the model with WhisperKit to validate it's
                    // complete. Only reached for a model present on disk with
                    // no completion metadata; serialized by `validationGate`
                    // so several multi-hundred-MB CoreML loads can't run at
                    // once just to be thrown away.
                    await Self.validationGate.wait()
                    defer { Self.validationGate.signalDetached() }
                    do {
                        let _ = try await WhisperKit(
                            modelFolder: modelPath.path,
                            verbose: false,
                            logLevel: .error,
                            load: true
                        )
                        
                        // If loading succeeded, mark it in our manager
                        modelManager.markModelAsDownloaded(whisperKitModelName)
                        return (model.name, true)
                    } catch {
                        // Model exists but is incomplete or corrupted
                        print("Model \(model.name) exists but is incomplete")
                        return (model.name, false)
                    }
                }
            }
            
            // Collect results
            for await (modelName, isComplete) in group {
                if isComplete {
                    newDownloadedModels.insert(modelName)
                }
            }
        }
        
        // Update the published properties
        await MainActor.run {
            self.downloadedModels = newDownloadedModels
            
            // Update loading states for downloaded models
            for model in ModelData.availableModels {
                if newDownloadedModels.contains(model.name) {
                    // Only set to downloaded if not already loaded
                    if modelLoadingStates[model.name] != .loaded {
                        setLoadingState(for: model.name, state: .downloaded)
                    }
                } else {
                    setLoadingState(for: model.name, state: .notDownloaded)
                }
            }
            
            // If no model is selected but we have downloaded models, select the first one
            // Or if the selected model is no longer available, select the first one
            if let selected = self.selectedModel, !newDownloadedModels.contains(selected) {
                // Previously selected model is no longer available
                self.selectedModel = newDownloadedModels.first
            } else if self.selectedModel == nil && !newDownloadedModels.isEmpty {
                self.selectedModel = newDownloadedModels.first
            }
            
            self.isCheckingModels = false
        }
    }
    
    func markModelAsDownloaded(_ modelName: String) {
        downloadedModels.insert(modelName)
        setLoadingState(for: modelName, state: .downloaded)
        
        // If this is the first downloaded model and no model is selected, select it
        if selectedModel == nil {
            selectedModel = modelName
        }
        
        // Also mark in persistent storage
        if let model = ModelData.availableModels.first(where: { $0.name == modelName }) {
            WhisperModelManager.shared.markModelAsDownloaded(model.whisperKitModelName)
        }
    }
    
    func getModelPath(for whisperKitModelName: String) -> URL {
        // Use the same path structure as WhisperKit
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return documentsPath
            .appendingPathComponent("huggingface")
            .appendingPathComponent("models")
            .appendingPathComponent("argmaxinc")
            .appendingPathComponent("whisperkit-coreml")
            .appendingPathComponent(whisperKitModelName)
    }
    
    func getLoadingState(for modelName: String) -> ModelLoadingState {
        // First check if this model is actually loaded in memory
        if selectedModel == modelName && loadedWhisperKit != nil {
            return .loaded
        }

        // Check for in-progress states (downloading, loading, validating)
        if let state = modelLoadingStates[modelName] {
            switch state {
            case .downloading, .loading, .validating:
                return state
            case .loaded:
                // Only return loaded if WhisperKit is actually loaded (checked above)
                return .downloaded
            case .downloaded, .notDownloaded:
                break
            }
        }

        // Determine state based on download status
        if downloadedModels.contains(modelName) {
            return .downloaded
        }

        return .notDownloaded
    }
    
    func setLoadingState(for modelName: String, state: ModelLoadingState) {
        modelLoadingStates[modelName] = state
    }
    
    func loadModel(_ modelName: String) async -> WhisperKit? {
        // Cancel any existing loading task
        currentLoadingTask?.cancel()
        
        // Clear loading states for all models that were loading
        await MainActor.run {
            for model in ModelData.availableModels {
                if modelLoadingStates[model.name] == .loading {
                    setLoadingState(for: model.name, state: .downloaded)
                }
            }
        }
        
        // Create new loading task
        let task = Task { () -> WhisperKit? in
            guard let modelInfo = ModelData.availableModels.first(where: { $0.name == modelName }) else {
                print("Model info not found for: \(modelName)")
                return nil
            }
            
            let whisperKitModelName = modelInfo.whisperKitModelName
            let modelPath = getModelPath(for: whisperKitModelName)
            
            guard WhisperModelManager.shared.isModelDownloaded(whisperKitModelName) else {
                print("Model \(modelName) is not downloaded")
                return nil
            }
            
            // Check if cancelled before starting
            if Task.isCancelled {
                print("Model loading cancelled for: \(modelName)")
                return nil
            }
            
            // Update state to loading
            await MainActor.run {
                setLoadingState(for: modelName, state: .loading)
            }
            
            do {
                print("Loading WhisperKit with model: \(modelName)")
                let whisperKit = try await WhisperKit(
                    modelFolder: modelPath.path,
                    verbose: false,
                    logLevel: .error
                )
                
                // Check if cancelled after loading
                if Task.isCancelled {
                    print("Model loading cancelled after load for: \(modelName)")
                    await MainActor.run {
                        setLoadingState(for: modelName, state: .downloaded)
                    }
                    return nil
                }
                
                // Update state to loaded
                await MainActor.run {
                    self.loadedWhisperKit = whisperKit
                    setLoadingState(for: modelName, state: .loaded)
                    // Clear loading states for other models
                    for model in ModelData.availableModels where model.name != modelName {
                        if modelLoadingStates[model.name] == .loaded || modelLoadingStates[model.name] == .loading {
                            setLoadingState(for: model.name, state: .downloaded)
                        }
                    }
                }
                
                print("WhisperKit loaded successfully")
                return whisperKit
            } catch {
                // Check if error is due to cancellation
                if Task.isCancelled {
                    print("Model loading cancelled: \(modelName)")
                } else {
                    print("Failed to load WhisperKit: \(error)")
                }
                
                // Revert state to downloaded
                await MainActor.run {
                    setLoadingState(for: modelName, state: .downloaded)
                }
                
                return nil
            }
        }
        
        currentLoadingTask = task
        return await task.value
    }

    // MARK: - Parakeet Model Loading

    func loadParakeetModel() async {
        // Skip if already downloading or loading
        guard parakeetLoadingState != .downloading && parakeetLoadingState != .loading else {
            print("Parakeet model already downloading/loading, skipping...")
            return
        }

        // Cancel any existing loading task (shouldn't happen with guard above, but just in case)
        currentParakeetLoadingTask?.cancel()

        let version = parakeetVersion
        let isAlreadyDownloaded = version.isDownloaded
        parakeetLoadingState = isAlreadyDownloaded ? .loading : .downloading
        failures[version.rawValue] = nil
        if !isAlreadyDownloaded {
            startMeter(version.rawValue, bytes: ModelCatalog.speech.first { $0.id == version.rawValue }?.bytes ?? 450_000_000)
        }
        let progress = fluidProgress(version.rawValue)

        // Create new loading task
        let task = Task { () -> Void in
            // Check if cancelled before starting
            if Task.isCancelled {
                print("Parakeet model loading cancelled")
                return
            }

            do {
                let transcriber = ParakeetTranscriber()
                try await transcriber.loadModel(version: version, progress: progress)

                // Check if cancelled after loading
                if Task.isCancelled {
                    print("Parakeet model loading cancelled after load")
                    await MainActor.run {
                        parakeetLoadingState = .notDownloaded
                    }
                    return
                }

                // Update state to loaded
                await MainActor.run {
                    self.loadedParakeetTranscriber = transcriber
                    self.parakeetLoadingState = .loaded
                    self.finishMeter(version.rawValue)
                    self.refreshParakeetDownloadState()
                }

                print("Parakeet model loaded successfully: \(parakeetVersion.displayName)")

            } catch {
                if Task.isCancelled {
                    print("Parakeet model loading cancelled: \(error)")
                } else {
                    print("Failed to load Parakeet model: \(error)")
                }

                await MainActor.run {
                    parakeetLoadingState = version.isDownloaded ? .downloaded : .notDownloaded
                    loadedParakeetTranscriber = nil
                    finishMeter(version.rawValue, error: error)
                }
            }
        }

        currentParakeetLoadingTask = task
        await task.value
    }

    /// Unload Parakeet model to free memory
    func unloadParakeetModel() {
        loadedParakeetTranscriber?.unloadModel()
        loadedParakeetTranscriber = nil

        parakeetLoadingState = parakeetVersion.isDownloaded ? .downloaded : .notDownloaded
        print("Parakeet model unloaded")
    }

    // MARK: - Kokoro TTS Model Loading

    func loadKokoroTtsModel() async {
        guard kokoroLoadingState != .downloading && kokoroLoadingState != .loading else {
            print("Kokoro TTS model already downloading/loading, skipping...")
            return
        }

        currentKokoroLoadingTask?.cancel()

        // Check if model is already cached
        let modelPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/fluidaudio/Models/kokoro")
        let isAlreadyDownloaded = FileManager.default.fileExists(atPath: modelPath.path)

        kokoroLoadingState = isAlreadyDownloaded ? .loading : .downloading
        failures["kokoro"] = nil
        if !isAlreadyDownloaded { startMeter("kokoro", bytes: ModelCatalog.kokoro.bytes) }
        let progress = fluidProgress("kokoro")

        let task = Task { () -> Void in
            if Task.isCancelled { return }

            do {
                let manager = KokoroTtsManager()
                let models = try await TtsModels.download(progressHandler: progress)
                try await manager.initialize(models: models)

                if Task.isCancelled {
                    manager.cleanup()
                    await MainActor.run {
                        kokoroLoadingState = .notDownloaded
                    }
                    return
                }

                // Apply saved voice preference
                if let savedVoice = UserDefaults.standard.string(forKey: "kokoroVoice") {
                    try? await manager.setDefaultVoice(savedVoice)
                    print("Kokoro TTS: applied saved voice '\(savedVoice)'")
                }

                await MainActor.run {
                    self.loadedTtsManager = manager
                    self.kokoroLoadingState = .loaded
                    self.finishMeter("kokoro")
                }

                print("Kokoro TTS model loaded successfully")
            } catch {
                if Task.isCancelled {
                    print("Kokoro TTS model loading cancelled: \(error)")
                } else {
                    print("Failed to load Kokoro TTS model: \(error)")
                }

                await MainActor.run {
                    kokoroLoadingState = Self.kokoroFolder.hasContent ? .downloaded : .notDownloaded
                    loadedTtsManager = nil
                    finishMeter("kokoro", error: error)
                }
            }
        }

        currentKokoroLoadingTask = task
        await task.value
    }

    func unloadKokoroTtsModel() {
        loadedTtsManager?.cleanup()
        loadedTtsManager = nil

        // Check if model files exist on disk
        let modelPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/fluidaudio/Models/kokoro")

        if FileManager.default.fileExists(atPath: modelPath.path) {
            kokoroLoadingState = .downloaded
        } else {
            kokoroLoadingState = .notDownloaded
        }
        print("Kokoro TTS model unloaded")
    }

    /// Unload WhisperKit model to free memory
    func unloadWhisperKitModel() {
        loadedWhisperKit = nil
        // Reset loading states to downloaded for all downloaded models
        for model in ModelData.availableModels where downloadedModels.contains(model.name) {
            setLoadingState(for: model.name, state: .downloaded)
        }
        print("WhisperKit model unloaded")
    }

    // MARK: - WhisperKit download

    /// Downloads a WhisperKit model, then checks it loads. Lives here, not in the view, so it survives switching pages.
    func downloadWhisperModel(_ model: ModelInfo, bytes: Int64, thenUse: Bool) {
        guard meters[model.name] == nil else { return }
        startMeter(model.name, bytes: bytes)
        setLoadingState(for: model.name, state: .downloading(progress: 0))
        Task {
            do {
                _ = try await WhisperModelDownloader.downloadModel(from: model) { progress in
                    let fraction = progress.fractionCompleted
                    let finished = progress.isFinished
                    Task { @MainActor in
                        let manager = ModelStateManager.shared
                        if finished { manager.meters[model.name]?.preparing() } else { manager.meters[model.name]?.update(fraction: fraction) }
                    }
                }
                markModelAsDownloaded(model.name)
                setLoadingState(for: model.name, state: .downloaded)
                finishMeter(model.name)
                if thenUse { use(whisper: model) }
            } catch {
                setLoadingState(for: model.name, state: .notDownloaded)
                finishMeter(model.name, error: error)
            }
        }
    }

    func use(whisper model: ModelInfo) {
        selectedEngine = .whisperKit
        if selectedModel == model.name {
            if loadedWhisperKit == nil { Task { _ = await loadModel(model.name) } }
        } else {
            selectedModel = model.name  // main.swift loads it
        }
    }

    func use(parakeet version: ParakeetVersion) {
        if selectedEngine == .parakeet, parakeetVersion == version, loadedParakeetTranscriber != nil { return }
        if parakeetVersion != version { unloadParakeetModel() }
        selectedEngine = .parakeet
        parakeetVersion = version
        Task { await loadParakeetModel() }
    }

    // MARK: - Deleting

    static let kokoroFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/fluidaudio/Models/kokoro")
    /// Left behind by older Murmur builds, which downloaded Parakeet v2 under its repo name.
    static let oldParakeetFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FluidAudio/parakeet-tdt-0.6b-v2-coreml")

    func delete(parakeet version: ParakeetVersion) {
        if parakeetVersion == version { unloadParakeetModel() }
        try? FileManager.default.removeItem(at: version.folder)
        refreshParakeetDownloadState()
        if parakeetVersion == version { parakeetLoadingState = .notDownloaded }
    }

    func delete(whisper model: ModelInfo) {
        if selectedModel == model.name { loadedWhisperKit = nil }
        try? FileManager.default.removeItem(at: WhisperModelManager.shared.getModelPath(for: model.whisperKitModelName))
        downloadedModels.remove(model.name)
        setLoadingState(for: model.name, state: .notDownloaded)
    }

    func deleteKokoro() {
        unloadKokoroTtsModel()
        try? FileManager.default.removeItem(at: Self.kokoroFolder)
        kokoroLoadingState = .notDownloaded
    }
}
