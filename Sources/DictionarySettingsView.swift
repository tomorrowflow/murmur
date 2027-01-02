import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SharedModels

/// Settings → Dictionary: words Murmur should spell your way, snippets, and learned suggestions.
struct DictionarySettingsView: View {
    @ObservedObject private var store = PersonalDictionaryStore.shared
    @ObservedObject private var learner = DictionaryLearner.shared
    @AppStorage(DictionaryLearner.providerKey) private var learningProvider = DictionaryLearner.provider.rawValue
    @State private var tidyProposal: [DictionaryEntry]?
    @State private var tidying = false
    @AppStorage(CorrectionWatcher.enabledKey) private var learn = true
    @State private var newSpoken = ""
    @State private var newWritten = ""
    @State private var newCue = ""
    @State private var newSnippet = ""
    @State private var transferMessage: String?
    @State private var editing: PersonalDictionaryStore.Suggestion?

    var body: some View {
        Form {
            if !store.suggestions.isEmpty {
                Section {
                    ForEach(store.suggestions) { s in
                        SuggestionRow(suggestion: s,
                                      add: { store.accept(s) },
                                      edit: { editing = s },
                                      dismiss: { store.dismiss(s) })
                    }
                    if store.suggestions.count > 1 {
                        HStack {
                            Spacer()
                            Button("Add All") { store.acceptAll(store.suggestions) }
                            Button("Dismiss All") { store.dismissAll(store.suggestions) }
                        }
                    }
                } header: {
                    Text("Suggestions (\(store.suggestions.count))")
                } footer: {
                    SettingsFooter {
                        Text("Misheard words Murmur learned, and corrections you made after it pasted. Adding one turns what Murmur heard (left) into the word on the right in future dictations, wherever it appears.")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
            }

            Section {
                ForEach(words) { entry in
                    row(entry) {
                        if entry.spoken.isEmpty {
                            Text("Always spell").foregroundColor(.secondary)
                        } else {
                            Text(entry.spoken).foregroundColor(.secondary)
                            Image(systemName: "arrow.right").font(.caption).foregroundColor(.secondary)
                        }
                        Text(entry.written)
                        if let context = entry.context, !context.isEmpty {
                            Text(context).font(.caption).foregroundColor(.secondary).lineLimit(1)
                        }
                    }
                }
                HStack {
                    TextField("Heard as", text: $newSpoken, prompt: Text("cloud code"))
                    Image(systemName: "arrow.right").foregroundColor(.secondary)
                    TextField("Write as", text: $newWritten, prompt: Text("Claude Code"))
                    Button("Add") {
                        store.entries.append(DictionaryEntry(kind: .word, spoken: newSpoken.trimmed, written: newWritten.trimmed))
                        newSpoken = ""; newWritten = ""
                    }
                    .disabled(newWritten.trimmed.isEmpty)
                }
                .labelsHidden()
                HStack {
                    Button("Import…", action: importCSV)
                    Button("Export…", action: exportCSV)
                        .disabled(words.isEmpty)
                    Button("Tidy Up…", action: tidyUp)
                        .disabled(words.count < 2 || tidying)
                        .help("Let the LLM merge words that mean the same term")
                    if tidying { ProgressView().controlSize(.small) }
                    if let transferMessage {
                        Text(transferMessage).font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                }
            } header: {
                Text("Words")
            } footer: {
                SettingsFooter {
                    Text("Whole words or phrases, in any capitals. Leave \u{201C}Heard as\u{201D} empty to only tell the LLM cleanup the spelling. To add a word from any app, select it and choose Services → Add to Murmur Dictionary from the right-click menu. Import and Export use the same CSV file as the whishper-reloaded dictionary (Term, Sounds like, Context); snippets are not included.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }

            Section {
                ForEach(snippets) { entry in
                    row(entry) {
                        Text("\u{201C}\(entry.spoken)\u{201D}").foregroundColor(.secondary)
                        Image(systemName: "arrow.right").font(.caption).foregroundColor(.secondary)
                        Text(entry.written).lineLimit(2)
                    }
                }
                VStack(alignment: .leading) {
                    TextField("Say", text: $newCue, prompt: Text("my calendar link"))
                    TextEditor(text: $newSnippet)
                        .font(.body)
                        .frame(minHeight: 50)
                        .overlay(alignment: .topLeading) {
                            if newSnippet.isEmpty {
                                Text("Text to insert").foregroundColor(.secondary.opacity(0.6)).padding(.leading, 5).allowsHitTesting(false)
                            }
                        }
                    HStack {
                        Spacer()
                        Button("Add Snippet") {
                            store.entries.append(DictionaryEntry(kind: .snippet, spoken: newCue.trimmed, written: newSnippet.trimmingCharacters(in: .whitespacesAndNewlines)))
                            newCue = ""; newSnippet = ""
                        }
                        .disabled(newCue.trimmed.isEmpty || newSnippet.trimmed.isEmpty)
                    }
                }
            } header: {
                Text("Snippets")
            } footer: {
                SettingsFooter {
                    Text("Say the phrase on its own and the text is pasted instead; say it inside a sentence and it's replaced there.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }

            learnSection

            ParakeetBoostSection()

            Section {
                Toggle("Learn from corrections I make after pasting", isOn: $learn)
            } footer: {
                SettingsFooter {
                    Text("A few seconds after pasting, Murmur looks at the text field again and suggests the words you corrected. It never reads password fields, skips dictations sent with Return, and keeps only the word pairs.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .alert("Tidy up the words?", isPresented: Binding(get: { tidyProposal != nil }, set: { if !$0 { tidyProposal = nil } })) {
            Button("Replace Words") {
                if let proposal = tidyProposal { store.replaceWords(with: proposal) }
                transferMessage = "Words tidied up; the previous dictionary was saved next to dictionary.json."
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let proposal = tidyProposal {
                Text("\(Set(words.map { DictionaryCSV.key($0.written) }).count) terms become \(Set(proposal.map { DictionaryCSV.key($0.written) }).count), with \(proposal.filter { !$0.spoken.isEmpty }.count) misheard spellings (now \(words.filter { !$0.spoken.isEmpty }.count)). A copy of the current dictionary is kept.")
            }
        }
        .sheet(item: $editing) { s in
            SuggestionEditor(suggestion: s,
                             add: { store.acceptEdited($0); editing = nil },
                             cancel: { editing = nil })
        }
        .onAppear {
            takePending()
            store.fillMissingExamples(from: DictionaryLearner.historyRecords())
        }
        .onChange(of: store.pendingWritten) { takePending() }
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "dictionary.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let terms = DictionaryCSV.terms(from: store.entries)
        do {
            try DictionaryCSV.write(terms).write(to: url, options: .atomic)
            transferMessage = "Exported \(terms.count) words."
        } catch {
            transferMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    private func importCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 1_048_576 else {
                transferMessage = "That file is larger than 1 MB."
                return
            }
            let (entries, summary) = DictionaryCSV.merge(try DictionaryCSV.read(data), into: store.entries)
            store.entries = entries
            var message = "Added \(summary.added), updated \(summary.updated)."
            if !summary.skipped.isEmpty {
                message += " Skipped \(summary.skipped.count) spelling(s) that belong to another word: \(summary.skipped.prefix(3).joined(separator: ", "))."
            }
            transferMessage = message
        } catch DictionaryCSV.ReadError.notUTF8 {
            transferMessage = "The file is not UTF-8 text."
        } catch DictionaryCSV.ReadError.noTermColumn {
            transferMessage = "The file needs a \u{201C}Term\u{201D} column."
        } catch {
            transferMessage = "Import failed: \(error.localizedDescription)"
        }
    }

    private var learnSection: some View {
        Section {
            Picker("Learn with", selection: $learningProvider) {
                Text("Claude (Anthropic API)").tag(LLMProvider.claude.rawValue)
                Text("LLM server").tag(LLMProvider.server.rawValue)
            }
            HStack {
                Button("Learn from History") { learner.learnFromHistory() }
                Button("Learn from Files…", action: learnFromFiles)
                Spacer()
            }
            .disabled(isLearning)
            if learner.queuedCount > 0 {
                HStack {
                    Text("\(learner.queuedCount) Claude Code messages waiting").foregroundColor(.secondary)
                    Spacer()
                    Button("Learn Now") { learner.learnFromQueue() }.disabled(isLearning)
                }
            }
            switch learner.status {
            case .idle: EmptyView()
            case .running(let done, let total):
                ProgressView(value: Double(done), total: Double(total)) {
                    Text("Learning… \(done) of \(total) requests").font(.caption)
                }
            case .finished(let message):
                Text(message).font(.caption).foregroundColor(.secondary)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            }
        } header: {
            Text("Learn misheard words")
        } footer: {
            SettingsFooter {
                Text("An LLM reads what you dictated and Claude's replies, finds the words speech recognition got wrong, and puts them in Suggestions. Files come from scripts/collect-dictations.py or History → Export for Dictionary on another Mac. With the Claude Code dictionary hook (Settings → Claude Code), prompts you dictate are learned from as you work. Claude uses the API key in Settings → Accounts.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private var isLearning: Bool {
        if case .running = learner.status { return true }
        return false
    }

    private func learnFromFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "jsonl") ?? .plainText, .json, .plainText]
        guard panel.runModal() == .OK else { return }
        learner.learn(fromFiles: panel.urls)
    }

    private func tidyUp() {
        tidying = true
        Task {
            do {
                tidyProposal = try await learner.tidyProposal()
            } catch {
                transferMessage = "Tidy up failed: \(error.localizedDescription)"
            }
            tidying = false
        }
    }

    /// Text sent from the Services menu becomes the new word's "Write as".
    private func takePending() {
        guard let text = store.pendingWritten else { return }
        newWritten = text
        store.pendingWritten = nil
    }

    private var words: [DictionaryEntry] { store.entries.filter { $0.kind == .word } }
    private var snippets: [DictionaryEntry] { store.entries.filter { $0.kind == .snippet } }

    private func row<Content: View>(_ entry: DictionaryEntry, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            content()
            Spacer()
            Button { store.entries.removeAll { $0.id == entry.id } } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Delete")
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespaces) }
}

/// Settings → Dictionary: let Parakeet listen for the Dictionary's words (extra ~100 MB model).
/// One suggestion: what Murmur heard → what it becomes, where it was found, and what the word is.
private struct SuggestionRow: View {
    let suggestion: PersonalDictionaryStore.Suggestion
    let add: () -> Void
    let edit: () -> Void
    let dismiss: () -> Void
    @State private var showsContext = false

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(suggestion.from).foregroundColor(.secondary)
                    Image(systemName: "arrow.right").font(.caption).foregroundColor(.secondary)
                    Text(suggestion.to).fontWeight(.medium)
                    Button { showsContext.toggle() } label: {
                        Image(systemName: "info.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("What this word is and where it was found")
                    .popover(isPresented: $showsContext, arrowEdge: .bottom) { details }
                }
                if let origin {
                    Text(origin).font(.caption).foregroundColor(.secondary)
                }
            }
            Spacer()
            Button("Add", action: add)
            Button("Edit…", action: edit)
            Button("Dismiss", action: dismiss)
        }
    }

    private var origin: String? {
        if let source = suggestion.source { return "Found in \(source)" }
        return suggestion.appName.map { "You corrected it in \($0)" } ?? "You corrected it after pasting"
    }

    private var details: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                Text("Heard as").foregroundColor(.secondary)
                Text(suggestion.from)
            }
            GridRow {
                Text("Becomes").foregroundColor(.secondary)
                Text(suggestion.to).fontWeight(.medium)
            }
            if let example = suggestion.example {
                GridRow(alignment: .top) {
                    Text("You said").foregroundColor(.secondary)
                    Text("\u{201C}\(example)\u{201D}").italic()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            GridRow(alignment: .top) {
                Text("What it is").foregroundColor(.secondary)
                Text(suggestion.context.flatMap { $0.isEmpty ? nil : $0 } ?? "No description")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let origin {
                GridRow {
                    Text("Source").foregroundColor(.secondary)
                    Text(origin)
                }
            }
        }
        .font(.callout)
        .frame(width: 300, alignment: .leading)
        .padding(12)
    }
}

/// Correct a suggestion before adding it.
private struct SuggestionEditor: View {
    @State private var suggestion: PersonalDictionaryStore.Suggestion
    @State private var context: String
    let add: (PersonalDictionaryStore.Suggestion) -> Void
    let cancel: () -> Void

    init(suggestion: PersonalDictionaryStore.Suggestion,
         add: @escaping (PersonalDictionaryStore.Suggestion) -> Void, cancel: @escaping () -> Void) {
        _suggestion = State(initialValue: suggestion)
        _context = State(initialValue: suggestion.context ?? "")
        self.add = add
        self.cancel = cancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit Suggestion").font(.headline)
            Form {
                TextField("Heard as", text: $suggestion.from)
                TextField("Becomes", text: $suggestion.to)
                TextField("What it is", text: $context, axis: .vertical).lineLimit(2...4)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button("Add") {
                    var edited = suggestion
                    edited.from = edited.from.trimmingCharacters(in: .whitespacesAndNewlines)
                    edited.to = edited.to.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmed = context.trimmingCharacters(in: .whitespacesAndNewlines)
                    edited.context = trimmed.isEmpty ? nil : trimmed
                    add(edited)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(suggestion.to.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

private struct ParakeetBoostSection: View {
    @AppStorage(VocabularyBooster.enabledKey) private var enabled = true
    @State private var downloaded = VocabularyBooster.isDownloaded
    @State private var downloading = false
    @State private var failure: String?

    var body: some View {
        Section {
            HStack {
                Toggle("Listen for these words while transcribing", isOn: $enabled)
                    .disabled(!downloaded)
                Spacer()
                if downloading {
                    ProgressView().controlSize(.small)
                    Text("Downloading about 100 MB\u{2026}").font(.caption).foregroundColor(.secondary)
                } else if downloaded {
                    Button("Delete Model", role: .destructive) { delete() }
                } else {
                    Button("Download (100 MB)") { download() }
                }
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            }
        } header: {
            Text("Recognition")
        } footer: {
            SettingsFooter {
                Text("A small second model listens for each word in the list and fixes Parakeet\u{2019}s spelling from the audio, even for mishearings you never added (\u{201C}Nematrin\u{201D} \u{2192} Nemotron). It's trained on English, adds a moment to each dictation, and works with Parakeet only, not WhisperKit.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private func download() {
        downloading = true
        failure = nil
        Task {
            do {
                try await VocabularyBooster.shared.download()
            } catch {
                failure = "Download failed: \(error.localizedDescription)"
            }
            downloading = false
            downloaded = VocabularyBooster.isDownloaded
        }
    }

    private func delete() {
        Task {
            await VocabularyBooster.shared.unload()
            try? FileManager.default.removeItem(at: VocabularyBooster.modelFolder)
            downloaded = VocabularyBooster.isDownloaded
        }
    }
}
