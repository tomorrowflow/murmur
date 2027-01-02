import AppKit
import SwiftUI
import SharedModels

/// What a model row shows: where the model is, and what you can do next.
private struct RowState {
    enum Phase {
        case notDownloaded
        case downloading(DownloadMeter)
        case busy(String)
        /// Downloaded, not in use or not loaded.
        case onDisk
        /// In use or loaded; the label says which.
        case active(String)
    }

    var phase: Phase
    var error: String?

    var isOnDisk: Bool {
        switch phase {
        case .onDisk, .active: return true
        default: return false
        }
    }
}

@MainActor
struct ModelsSettingsView: View {
    @ObservedObject private var models = ModelStateManager.shared
    @ObservedObject private var live = LiveTranscriber.shared
    @ObservedObject private var account = HuggingFaceAccount.shared
    @StateObject private var neutts = NeuTTSSettingsModel()
    @State private var diskSizes: [String: Int64] = [:]
    @State private var pendingDelete: ModelEntry?
    @State private var oldParakeetSize: Int64 = 0

    var body: some View {
        Form {
            guide

            Section {
                ForEach(ModelCatalog.speech) { row($0) }
            } header: {
                Text("Speech recognition")
            } footer: {
                SettingsFooter {
                    footnote("Murmur transcribes with the model marked In use. Only that one is kept in memory.")
                }
            }

            Section {
                row(ModelCatalog.nemotron)
            } header: {
                Text("Live text")
            }

            Section {
                row(ModelCatalog.kokoro)
                row(ModelCatalog.neutts)
            } header: {
                Text("Read Aloud voices")
            } footer: {
                SettingsFooter {
                    footnote("Choose the engine and voice under Read Aloud. Cloning a voice with NeuTTS downloads its voice encoder (about 50 MB) the first time.")
                }
            }

            if oldParakeetSize > 0 { leftovers }
        }
        .formStyle(.grouped)
        .task { await refreshDisk() }
        .onChange(of: models.meters.count) { Task { await refreshDisk() } }
        .onChange(of: live.meter == nil) { Task { await refreshDisk() } }
        .onChange(of: neutts.isDownloaded) { Task { await refreshDisk() } }
        .confirmationDialog(
            "Delete \(pendingDelete?.name ?? "this model")?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { entry in
            Button("Delete", role: .destructive) { delete(entry) }
        } message: { entry in
            Text("This frees \(Self.megabytes(diskSizes[entry.id] ?? entry.bytes)). You can download it again at any time.")
        }
    }

    // MARK: Guide

    private var guide: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                advice("English", "Parakeet v2")
                advice("German and other European languages", "Parakeet v3, which detects the language itself")
                advice("Japanese, Chinese, Korean and other languages", "Whisper Large v3 Turbo, with the language set under Dictation")
                advice("Read Aloud", "Kokoro for English; NeuTTS for other languages or your own voice")
            }
            .padding(.vertical, 2)
        } header: {
            Text("Which model should I use?")
        } footer: {
            SettingsFooter {
                footnote("Every model runs on this Mac. Your audio never leaves it; models are downloaded once from Hugging Face.")
            }
        }
    }

    private func advice(_ situation: String, _ model: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(situation).fontWeight(.medium)
            Text("→").foregroundColor(.secondary)
            Text(model)
        }
    }

    // MARK: Rows

    private func row(_ entry: ModelEntry) -> some View {
        let state = state(of: entry)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(entry.name).font(.headline)
                        if let badge = entry.badge {
                            Text(badge)
                                .font(.caption)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        }
                    }
                    Text(entry.summary)
                    Text("Use it when: \(entry.useWhen)")
                        .font(.callout).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    details(entry)
                }
                Spacer(minLength: 8)
                actions(entry, state)
            }
            progress(state)
            if let error = state.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private func details(_ entry: ModelEntry) -> some View {
        let size = diskSizes[entry.id].map { "\(Self.megabytes($0)) on disk" } ?? Self.megabytes(entry.bytes)
        return HStack(spacing: 6) {
            Text([entry.languages, entry.speed, size, entry.maker].joined(separator: " · "))
            Link("Hugging Face", destination: entry.link)
        }
        .font(.caption)
        .foregroundColor(.secondary)
    }

    @ViewBuilder private func progress(_ state: RowState) -> some View {
        switch state.phase {
        case .downloading(let meter):
            VStack(alignment: .leading, spacing: 2) {
                if meter.phase == .preparing {
                    ProgressView().progressViewStyle(.linear)
                    Text("Preparing it for the Neural Engine. This happens once and can take a minute.")
                } else {
                    ProgressView(value: meter.fraction)
                    Text(Self.describe(meter))
                }
            }
            .font(.caption).foregroundColor(.secondary)
        case .busy(let message):
            VStack(alignment: .leading, spacing: 2) {
                ProgressView().progressViewStyle(.linear)
                Text(message)
            }
            .font(.caption).foregroundColor(.secondary)
        default:
            EmptyView()
        }
    }

    @ViewBuilder private func actions(_ entry: ModelEntry, _ state: RowState) -> some View {
        HStack(spacing: 6) {
            switch state.phase {
            case .notDownloaded:
                primaryButton(entry)
            case .onDisk:
                secondaryButton(entry)
            case .active(let label):
                Label(label, systemImage: "checkmark.circle.fill")
                    .foregroundColor(.green)
                    .labelStyle(.titleAndIcon)
            case .downloading, .busy:
                EmptyView()
            }
            Menu {
                Link("Open on Hugging Face", destination: entry.link)
                if let folder = folder(of: entry), state.isOnDisk {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    Divider()
                    Button("Delete Download…", role: .destructive) { pendingDelete = entry }
                        .disabled(isInUse(entry))
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    @ViewBuilder private func primaryButton(_ entry: ModelEntry) -> some View {
        switch entry.kind {
        case .parakeet(let version):
            Button("Download and Use") { models.use(parakeet: version) }
        case .whisper(let info):
            Button("Download and Use") { models.downloadWhisperModel(info, bytes: entry.bytes, thenUse: true) }
        case .nemotron:
            Button("Download") { Task { try? await live.download() } }
        case .kokoro:
            Button("Download") { Task { await models.loadKokoroTtsModel() } }
        case .neutts:
            if account.token == nil {
                Button("Sign In to Hugging Face…") { SettingsNavigator.shared.page = .accounts }
            } else {
                Button("Download") { Task { _ = await neutts.downloadFiles(encoder: false) } }
                    .disabled(account.status.blocksDownload)
            }
        }
    }

    @ViewBuilder private func secondaryButton(_ entry: ModelEntry) -> some View {
        switch entry.kind {
        case .parakeet(let version):
            Button("Use") { models.use(parakeet: version) }
        case .whisper(let info):
            Button("Use") { models.use(whisper: info) }
        case .kokoro:
            Button("Load") { Task { await models.loadKokoroTtsModel() } }
        case .nemotron:
            Text("Loads when live text is on").font(.caption).foregroundColor(.secondary)
        case .neutts:
            EmptyView()
        }
    }

    // MARK: State

    private func state(of entry: ModelEntry) -> RowState {
        switch entry.kind {
        case .parakeet(let version):
            if let meter = models.meters[entry.id] { return RowState(phase: .downloading(meter)) }
            let error = models.failures[entry.id]
            if models.selectedEngine == .parakeet && models.parakeetVersion == version {
                switch models.parakeetLoadingState {
                case .loaded: return RowState(phase: .active("In use"))
                case .loading: return RowState(phase: .busy("Loading into memory…"), error: error)
                case .downloading: return RowState(phase: .busy("Starting the download…"), error: error)
                default: break
                }
            }
            return RowState(phase: models.downloadedParakeetVersions.contains(version) ? .onDisk : .notDownloaded, error: error)

        case .whisper(let info):
            if let meter = models.meters[entry.id] { return RowState(phase: .downloading(meter)) }
            let error = models.failures[entry.id]
            switch models.getLoadingState(for: info.name) {
            case .loaded: return RowState(phase: .active("In use"))
            case .loading: return RowState(phase: .busy("Loading into memory…"), error: error)
            case .validating: return RowState(phase: .busy("Checking the download…"), error: error)
            case .downloading: return RowState(phase: .busy("Starting the download…"), error: error)
            case .downloaded: return RowState(phase: .onDisk, error: error)
            case .notDownloaded: return RowState(phase: .notDownloaded, error: error)
            }

        case .nemotron:
            if let meter = live.meter { return RowState(phase: .downloading(meter)) }
            switch live.state {
            case .ready: return RowState(phase: .active("Loaded"))
            case .loading: return RowState(phase: .busy(live.isDownloaded ? "Loading into memory…" : "Starting the download…"))
            case .failed(let message): return RowState(phase: live.isDownloaded ? .onDisk : .notDownloaded, error: message)
            case .notDownloaded: return RowState(phase: live.isDownloaded ? .onDisk : .notDownloaded)
            }

        case .kokoro:
            if let meter = models.meters[entry.id] { return RowState(phase: .downloading(meter)) }
            let error = models.failures[entry.id]
            switch models.kokoroLoadingState {
            case .loaded: return RowState(phase: .active("Loaded"))
            case .loading: return RowState(phase: .busy("Loading into memory…"), error: error)
            case .downloading: return RowState(phase: .busy("Starting the download…"), error: error)
            default: return RowState(phase: ModelStateManager.kokoroFolder.hasContent ? .onDisk : .notDownloaded, error: error)
            }

        case .neutts:
            if let meter = neutts.meter { return RowState(phase: .downloading(meter)) }
            var error: String?
            if case .failed(let message) = neutts.download { error = message }
            if !neutts.isDownloaded, case .noAccess = account.status {
                error = "Accept the model's terms on Hugging Face first (Accounts)."
            }
            return RowState(phase: neutts.isDownloaded ? .active("Ready") : .notDownloaded, error: error)
        }
    }

    private func isInUse(_ entry: ModelEntry) -> Bool {
        switch entry.kind {
        case .parakeet(let version): return models.selectedEngine == .parakeet && models.parakeetVersion == version
        case .whisper(let info): return models.selectedEngine == .whisperKit && models.selectedModel == info.name
        default: return false
        }
    }

    private func folder(of entry: ModelEntry) -> URL? {
        switch entry.kind {
        case .parakeet(let version): return version.folder
        case .whisper(let info): return WhisperModelManager.shared.getModelPath(for: info.whisperKitModelName)
        case .nemotron: return LiveTranscriber.modelFolder
        case .kokoro: return ModelStateManager.kokoroFolder
        case .neutts: return NeuTTSEngine.modelsFolder
        }
    }

    private func delete(_ entry: ModelEntry) {
        switch entry.kind {
        case .parakeet(let version): models.delete(parakeet: version)
        case .whisper(let info): models.delete(whisper: info)
        case .nemotron: live.delete()
        case .kokoro: models.deleteKokoro()
        case .neutts: neutts.deleteModel()
        }
        diskSizes[entry.id] = nil
    }

    // MARK: Leftovers

    private var leftovers: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Old Parakeet v2 download")
                    Text("\(Self.megabytes(oldParakeetSize)) from an older version of Murmur, no longer used.")
                        .font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Button("Delete") {
                    try? FileManager.default.removeItem(at: ModelStateManager.oldParakeetFolder)
                    oldParakeetSize = 0
                }
            }
        } header: {
            Text("Cleanup")
        }
    }

    // MARK: Disk

    /// Sizes of downloaded models, measured off the main thread.
    private func refreshDisk() async {
        models.refreshParakeetDownloadState()
        neutts.reload()
        let entries = ModelCatalog.speech + [ModelCatalog.nemotron, ModelCatalog.kokoro, ModelCatalog.neutts]
        let folders = entries.compactMap { entry in folder(of: entry).map { (entry.id, $0) } }
        let old = ModelStateManager.oldParakeetFolder
        let (sizes, oldSize) = await Task.detached(priority: .utility) { () -> ([String: Int64], Int64) in
            var sizes: [String: Int64] = [:]
            for (id, url) in folders where url.hasContent {
                let size = url.diskSize
                if size > 1_000_000 { sizes[id] = size }
            }
            return (sizes, old.hasContent ? old.diskSize : 0)
        }.value
        diskSizes = sizes
        oldParakeetSize = oldSize
    }

    // MARK: Formatting

    private func footnote(_ text: String) -> some View {
        Text(text).font(.caption).foregroundColor(.secondary)
    }

    static func megabytes(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000
            ? String(format: "%.1f GB", Double(bytes) / 1e9)
            : "\(Int((Double(bytes) / 1e6).rounded())) MB"
    }

    static func describe(_ meter: DownloadMeter) -> String {
        var parts = ["\(megabytes(meter.doneBytes)) of about \(megabytes(meter.totalBytes))"]
        if meter.bytesPerSecond > 0 {
            parts.append(String(format: "%.1f MB/s", meter.bytesPerSecond / 1e6))
        }
        if let left = meter.secondsLeft {
            parts.append(left < 60 ? "less than a minute left" : "about \(Int((left / 60).rounded())) min left")
        }
        return parts.joined(separator: " · ")
    }
}
