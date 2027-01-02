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
    @ObservedObject private var health = LLMHealth.shared

    /// Why the chosen model won't work, from the server's list or the last chat.
    private var modelProblem: String? {
        if let error = viewModel.modelsError { return error }
        let model = viewModel.ollamaModel
        if !model.isEmpty, !viewModel.availableModels.isEmpty, !viewModel.availableModels.contains(model) {
            return "\u{201C}\(model)\u{201D} isn't on the server anymore. Pick another model."
        }
        if let failure = health.failure, viewModel.testResult == .idle { return "Last attempt failed: \(failure)" }
        return nil
    }

    var body: some View {
        Section {
            HStack(spacing: 8) {
                Text("Provider").frame(width: labelWidth, alignment: .leading)
                Picker("", selection: $viewModel.provider) {
                    Text("OpenAI-compatible server").tag(LLMProvider.server)
                    Text("Claude (Anthropic API)").tag(LLMProvider.claude)
                }
                .labelsHidden()
            }

            if viewModel.provider == .claude {
                claudeFields
            } else {
                serverFields
            }

            HStack(spacing: 8) {
                Button("Test") { viewModel.testModel() }
                    .disabled((viewModel.provider == .server && viewModel.ollamaModel.isEmpty) || viewModel.testResult == .running)
                switch viewModel.testResult {
                case .idle: EmptyView()
                case .running: ProgressView().controlSize(.small)
                case .answered(let seconds):
                    Label(String(format: "Answered in %.1f s", seconds), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11)).foregroundStyle(.green)
                case .failed(let message):
                    Text(message).font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
        } header: {
            Text("LLM")
        } footer: {
            SettingsFooter {
                caption("Used by dictation cleanup, modes, translation, command mode, Claude Code recaps, Read Aloud answers and the dictionary. A server is any OpenAI-compatible one, such as Ollama; its API key is sent as a Bearer token. Claude uses the Anthropic API and bills your Console account. Keys are kept in the Keychain.")
            }
        }
        .onAppear { viewModel.load() }
        .onChange(of: viewModel.ollamaModel) { viewModel.testResult = .idle }
        .onChange(of: viewModel.claudeModel) { viewModel.testResult = .idle }
        .onChange(of: viewModel.provider) {
            viewModel.testResult = .idle
            if viewModel.provider == .claude { viewModel.refreshClaudeModels() }
        }
        .onChange(of: viewModel.ollamaURL) {
            // Debounced: this fires per keystroke, and each refresh is a live /v1/models request.
            viewModel.scheduleModelsRefresh()
        }
    }

    @ViewBuilder private var claudeFields: some View {
        HStack(spacing: 8) {
            Text("API Key").frame(width: labelWidth, alignment: .leading)
            SecureField("", text: $viewModel.claudeAPIKey, prompt: Text("sk-ant-… from platform.claude.com"))
                .textFieldStyle(.roundedBorder)
                .onSubmit { viewModel.refreshClaudeModels() }
        }
        .labelsHidden()

        HStack(spacing: 8) {
            Text("Model").frame(width: labelWidth, alignment: .leading)
            Picker("", selection: $viewModel.claudeModel) {
                ForEach(viewModel.claudeModelChoices, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            Button(action: { viewModel.refreshClaudeModels() }) {
                Image(systemName: "arrow.clockwise").font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .help("Refresh the list of Claude models")
        }
        if let error = viewModel.claudeModelsError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11)).foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var serverFields: some View {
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

            if let problem = modelProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(.orange)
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
            SettingsFooter {
                caption("Needed when Read Aloud answers or the podcast search the web. Get a key at ollama.com/settings/keys.")
            }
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
            SettingsFooter {
                caption("Double-tap and hold Left Option while Murmur reads, including Claude Code recaps: reading stops, you ask a question, and Murmur answers about the text when you let go. Press Escape to stop reading. Reading and answers are in English; other languages are translated first. Web search needs the Ollama key in Accounts.")
            }
        }
        .onAppear { viewModel.load() }
    }
}

struct DraftEditingSection: View {
    @StateObject private var viewModel = ReadAloudSettingsViewModel()

    var body: some View {
        Section {
            FeatureVoicePicker(feature: .draftEditing)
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
            SettingsFooter {
                caption("The Draft Editing shortcut (General) edits the open document by voice. Auto-detect tries TextMate first, then Obsidian. Obsidian needs the Murmur Bridge plugin in your vault.")
            }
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
    @Published var modelsError: String?
    @Published var provider: LLMProvider = .server { didSet { persist(provider.rawValue, forKey: LLMProvider.defaultsKey) } }
    @Published var claudeAPIKey: String = "" { didSet { persistSecret(claudeAPIKey, forKey: LLMClient.claudeAPIKeyKey) } }
    @Published var claudeModel: String = LLMClient.defaultClaudeModel { didSet { persist(claudeModel, forKey: LLMClient.claudeModelKey) } }
    @Published var claudeModels: [String] = []
    @Published var claudeModelsError: String?

    /// The models the key can use, or the default until the list has loaded.
    var claudeModelChoices: [String] {
        var models = claudeModels.isEmpty ? [LLMClient.defaultClaudeModel] : claudeModels
        if !models.contains(claudeModel) { models.insert(claudeModel, at: 0) }
        return models
    }

    func refreshClaudeModels() {
        let key = claudeAPIKey
        guard !key.isEmpty else { return }
        Task {
            var models: [String] = []
            var failure: String?
            do {
                models = try await LLMClient.fetchClaudeModels(apiKey: key)
            } catch {
                failure = "Couldn't list the Claude models: \(error.localizedDescription)"
            }
            await MainActor.run {
                self.claudeModels = models
                self.claudeModelsError = failure
            }
        }
    }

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
        provider = LLMProvider.current
        claudeAPIKey = SecretsStore.get(LLMClient.claudeAPIKeyKey) ?? ""
        let chosen = defaults.string(forKey: LLMClient.claudeModelKey) ?? ""
        claudeModel = chosen.isEmpty ? LLMClient.defaultClaudeModel : chosen
        if provider == .claude { refreshClaudeModels() }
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
            var models: [String] = []
            var failure: String?
            do {
                models = try await LLMClient.fetchModels(baseURL: url)
            } catch {
                failure = "Couldn't list the server's models: \(error.localizedDescription)"
            }
            await MainActor.run {
                self.availableModels = models
                self.modelsError = failure
                self.isLoadingModels = false
            }
        }
    }

    enum TestResult: Equatable { case idle, running, answered(TimeInterval), failed(String) }
    @Published var testResult: TestResult = .idle

    /// One tiny chat with the chosen model, so a dead model shows up here and not mid-dictation.
    func testModel() {
        testResult = .running
        let started = Date()
        Task {
            let result: TestResult
            do {
                let answer = try await LLMClient().chat(system: "Answer with one word.", user: "Say OK.")
                result = answer.isEmpty ? .failed("The model answered with nothing.") : .answered(Date().timeIntervalSince(started))
            } catch {
                result = .failed(error.localizedDescription)
            }
            await MainActor.run { self.testResult = result }
        }
    }
}
