import Cocoa
import SwiftUI
import SharedModels

private let labelWidth: CGFloat = 120

private func caption(_ text: String) -> some View {
    Text(text).font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
}

/// The OpenAI-compatible server behind cleanup, translation, command mode, recaps and Read Aloud answers.
struct LLMServerSection: View {
    @StateObject private var viewModel = ReadAloudSettingsViewModel()

    var body: some View {
        Section {
            HStack(spacing: 8) {
                Text("Server URL").frame(width: labelWidth, alignment: .leading)
                TextField("", text: $viewModel.ollamaURL, prompt: Text("http://localhost:11434"))
                    .textFieldStyle(.roundedBorder)
            }
            .labelsHidden()

            HStack(spacing: 8) {
                Text("API Key").frame(width: labelWidth, alignment: .leading)
                SecureField("", text: $viewModel.llmServerAPIKey, prompt: Text("Optional, for servers that need one"))
                    .textFieldStyle(.roundedBorder)
            }
            .labelsHidden()

            HStack(spacing: 8) {
                Text("Model").frame(width: labelWidth, alignment: .leading)
                if viewModel.availableModels.isEmpty {
                    TextField("", text: $viewModel.ollamaModel, prompt: Text("e.g. llama3.2, qwen2.5"))
                        .textFieldStyle(.roundedBorder)
                } else {
                    Picker("", selection: $viewModel.ollamaModel) {
                        if viewModel.ollamaModel.isEmpty || !viewModel.availableModels.contains(viewModel.ollamaModel) {
                            Text("Select a model...").tag("")
                        }
                        ForEach(viewModel.availableModels, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                }
                Button(action: { viewModel.refreshModels() }) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .help("Refresh model list from the LLM server")
                .disabled(viewModel.isLoadingModels)
                if viewModel.isLoadingModels { ProgressView().controlSize(.small) }
            }
            .labelsHidden()
        } header: {
            Text("LLM server")
        } footer: {
            caption("Any OpenAI-compatible server, such as Ollama. Used by dictation cleanup, modes, translation, command mode, Claude Code recaps and Read Aloud answers. The API key is sent as a Bearer token and kept in the Keychain.")
        }
        .onAppear { viewModel.load() }
        .onChange(of: viewModel.ollamaURL) {
            // Debounced: this fires per keystroke, and each refresh is a live /v1/models request.
            viewModel.scheduleModelsRefresh()
        }
    }
}

struct WebSearchKeySection: View {
    @StateObject private var viewModel = ReadAloudSettingsViewModel()

    var body: some View {
        Section {
            HStack(spacing: 8) {
                Text("Ollama API Key").frame(width: labelWidth, alignment: .leading)
                SecureField("", text: $viewModel.ollamaAPIKey, prompt: Text("From ollama.com"))
                    .textFieldStyle(.roundedBorder)
            }
            .labelsHidden()
        } header: {
            Text("Web search")
        } footer: {
            caption("Needed when Read Aloud answers or the podcast search the web. Get a key at ollama.com/settings/keys.")
        }
        .onAppear { viewModel.load() }
    }
}

/// What happens when you ask about what's being read: interrupting, web search, resuming.
struct ReadAloudAnswersSection: View {
    @StateObject private var viewModel = ReadAloudSettingsViewModel()

    var body: some View {
        Section {
            Toggle("Search the web for answers", isOn: $viewModel.webSearchEnabled)
            Picker("After an answer", selection: $viewModel.resumeBehavior) {
                Text("Ask to continue").tag("ask")
                Text("Continue after 2 seconds").tag("auto")
                Text("Stop").tag("stop")
            }
        } header: {
            Text("Questions while reading")
        } footer: {
            caption("Double-tap and hold Left Option while Murmur reads, including Claude Code recaps: reading stops, you ask a question, and Murmur answers about the text when you let go. Press Escape to stop reading. Reading and answers are in English; other languages are translated first. Web search needs the Ollama key in Accounts.")
        }
        .onAppear { viewModel.load() }
    }
}

struct DraftEditingSection: View {
    @StateObject private var viewModel = ReadAloudSettingsViewModel()

    var body: some View {
        Section {
            Picker("Editor", selection: $viewModel.draftEditingEditor) {
                Text("Auto-detect").tag("auto")
                Text("TextMate").tag("textmate")
                Text("Obsidian").tag("obsidian")
            }
            if viewModel.draftEditingEditor == "obsidian" || viewModel.draftEditingEditor == "auto" {
                HStack(spacing: 8) {
                    Text("Obsidian plugin")
                    Spacer()
                    Circle()
                        .fill(viewModel.obsidianPluginReachable ? Color.green : Color.red)
                        .frame(width: 8, height: 8)
                    Text(viewModel.obsidianPluginReachable ? "Connected" : "Not reachable")
                        .foregroundColor(.secondary)
                    Button(action: { viewModel.checkObsidianPlugin() }) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    .help("Check the connection to the Murmur Bridge plugin")
                }
            }
        } header: {
            Text("Editor")
        } footer: {
            caption("The Draft Editing shortcut (General) edits the open document by voice. Auto-detect tries TextMate first, then Obsidian. Obsidian needs the Murmur Bridge plugin in your vault.")
        }
        .onAppear {
            viewModel.load()
            viewModel.checkObsidianPlugin()
        }
    }
}

class ReadAloudSettingsViewModel: ObservableObject {
    // Changes to these properties are persisted to UserDefaults immediately
    // via didSet — no explicit Save action is exposed. `isLoading` suppresses
    // the write-back during initial population so load() stays idempotent.
    private var isLoading = false

    @Published var ollamaURL: String = "" { didSet { persist(ollamaURL, forKey: "readAloud.ollamaURL") } }
    @Published var ollamaModel: String = "" { didSet { persist(ollamaModel, forKey: "readAloud.ollamaModel") } }
    @Published var llmServerAPIKey: String = "" { didSet { persistSecret(llmServerAPIKey, forKey: LLMClient.serverAPIKeyDefaultsKey) } }
    @Published var webSearchEnabled: Bool = false { didSet { persist(webSearchEnabled, forKey: "readAloud.webSearchEnabled") } }
    @Published var ollamaAPIKey: String = "" { didSet { persistSecret(ollamaAPIKey, forKey: "readAloud.ollamaAPIKey") } }
    @Published var resumeBehavior: String = "ask" { didSet { persist(resumeBehavior, forKey: "readAloud.resumeBehavior") } }
    @Published var draftEditingEditor: String = "auto" { didSet { persist(draftEditingEditor, forKey: "draftEditing.editor") } }
    @Published var obsidianPluginReachable: Bool = false
    @Published var availableModels: [String] = []
    @Published var isLoadingModels: Bool = false

    private func persist(_ value: Any, forKey key: String) {
        guard !isLoading else { return }
        UserDefaults.standard.set(value, forKey: key)
    }

    private func persistSecret(_ value: String, forKey key: String) {
        guard !isLoading else { return }
        SecretsStore.set(value, forKey: key)
    }

    func load() {
        isLoading = true
        defer { isLoading = false }
        let defaults = UserDefaults.standard
        ollamaURL = defaults.string(forKey: "readAloud.ollamaURL") ?? "http://localhost:11434"
        ollamaModel = defaults.string(forKey: "readAloud.ollamaModel") ?? ""
        llmServerAPIKey = SecretsStore.get(LLMClient.serverAPIKeyDefaultsKey) ?? ""
        webSearchEnabled = defaults.bool(forKey: "readAloud.webSearchEnabled")
        ollamaAPIKey = SecretsStore.get("readAloud.ollamaAPIKey") ?? ""
        resumeBehavior = defaults.string(forKey: "readAloud.resumeBehavior") ?? "ask"
        draftEditingEditor = defaults.string(forKey: "draftEditing.editor") ?? "auto"
    }

    /// Coalesces the per-keystroke URL changes into one request.
    private var modelsRefreshWorkItem: DispatchWorkItem?

    func scheduleModelsRefresh() {
        modelsRefreshWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.refreshModels() }
        modelsRefreshWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }

    func checkObsidianPlugin() {
        Task {
            let reachable = await ObsidianAdapter.isCompanionRunning()
            await MainActor.run {
                self.obsidianPluginReachable = reachable
            }
        }
    }

    func refreshModels() {
        isLoadingModels = true
        let url = ollamaURL
        Task {
            let models = await LLMClient.listModels(baseURL: url)
            await MainActor.run {
                self.availableModels = models
                self.isLoadingModels = false
            }
        }
    }
}
