import SwiftUI
import SharedModels

/// Settings → Dictionary: words Murmur should spell your way, snippets, and learned suggestions.
struct DictionarySettingsView: View {
    @ObservedObject private var store = PersonalDictionaryStore.shared
    @AppStorage(CorrectionWatcher.enabledKey) private var learn = true
    @State private var newSpoken = ""
    @State private var newWritten = ""
    @State private var newCue = ""
    @State private var newSnippet = ""

    var body: some View {
        Form {
            if !store.suggestions.isEmpty {
                Section {
                    ForEach(store.suggestions) { s in
                        HStack {
                            Text(s.from).strikethrough().foregroundColor(.secondary)
                            Image(systemName: "arrow.right").font(.caption).foregroundColor(.secondary)
                            Text(s.to).fontWeight(.medium)
                            if let app = s.appName { Text("in \(app)").font(.caption).foregroundColor(.secondary) }
                            Spacer()
                            Button("Add") { store.accept(s) }
                            Button("Dismiss") { store.dismiss(s) }
                        }
                    }
                } header: {
                    Text("Suggestions")
                } footer: {
                    Text("Corrections you made after Murmur pasted. Adding one replaces the left spelling with the right one in future dictations, wherever it appears.")
                        .font(.caption).foregroundColor(.secondary)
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
            } header: {
                Text("Words")
            } footer: {
                Text("Whole words or phrases, in any capitals. Leave \u{201C}Heard as\u{201D} empty to only tell the LLM cleanup the spelling. To add a word from any app, select it and choose Services → Add to Murmur Dictionary from the right-click menu.")
                    .font(.caption).foregroundColor(.secondary)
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
                Text("Say the phrase on its own and the text is pasted instead; say it inside a sentence and it's replaced there.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section {
                Toggle("Learn from corrections I make after pasting", isOn: $learn)
            } footer: {
                Text("A few seconds after pasting, Murmur looks at the text field again and suggests the words you corrected. It never reads password fields, skips dictations sent with Return, and keeps only the word pairs.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: takePending)
        .onChange(of: store.pendingWritten) { takePending() }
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
