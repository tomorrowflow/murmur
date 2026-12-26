import AppKit
import SwiftUI
import SharedModels
import UniformTypeIdentifiers

struct DictationSettingsView: View {
    @AppStorage("stt.language") private var language = "en"
    @AppStorage("stt.preventSleep") private var preventSleep = true
    @AppStorage("ptt.spaceToHandsFree") private var spaceToHandsFree = true
    @AppStorage("stt.leaveOnClipboard") private var leaveOnClipboard = false
    @AppStorage(AppDelegate.backtrackKey) private var backtrack = true
    @AppStorage(AppDelegate.translateToKey) private var translateTo = ""
    @AppStorage(AudioTranscriptionManager.trimSilenceKey) private var trimSilence = true
    @AppStorage(DictationModeStore.instructionsKey) private var userInstructions = ""
    @AppStorage(DictationModeStore.aboutMeKey) private var aboutMe = ""
    @ObservedObject private var store = DictationModeStore.shared
    @State private var editing: DictationMode?

    static let languages: [(code: String, name: String)] = [
        ("auto", "Auto-detect"), ("en", "English"), ("de", "German"), ("fr", "French"),
        ("es", "Spanish"), ("it", "Italian"), ("pt", "Portuguese"), ("nl", "Dutch"),
        ("pl", "Polish"), ("sv", "Swedish"), ("da", "Danish"), ("no", "Norwegian"),
        ("fi", "Finnish"), ("cs", "Czech"), ("tr", "Turkish"), ("ru", "Russian"),
        ("uk", "Ukrainian"), ("ja", "Japanese"), ("ko", "Korean"), ("zh", "Chinese"),
    ]

    /// Target languages for translation, by English name (what the LLM is told).
    static var translationLanguages: [String] { languages.filter { $0.code != "auto" }.map(\.name) }

    var body: some View {
        Form {
            Section {
                Picker("Language", selection: $language) {
                    ForEach(Self.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
                Picker("Translate into", selection: $translateTo) {
                    Text("Don't translate").tag("")
                    ForEach(Self.translationLanguages, id: \.self) { Text($0).tag($0) }
                }
            } header: {
                Text("Language")
            } footer: {
                Text("Language is used by WhisperKit; Parakeet v3 detects its 25 European languages by itself, Parakeet v2 is English only. Translation goes through the LLM from the Read Aloud settings, so it needs that model to be reachable; modes can choose their own target.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section {
                Toggle("Keep the Mac awake while recording", isOn: $preventSleep)
                Toggle("Press Space while holding Right Option to go hands-free", isOn: $spaceToHandsFree)
                Toggle("Leave the transcript on the clipboard after pasting", isOn: $leaveOnClipboard)
                Toggle("Say \u{201C}scratch that\u{201D} to drop the sentence before it", isOn: $backtrack)
                Toggle("Skip long pauses before transcribing", isOn: $trimSilence)
            } header: {
                Text("Recording")
            } footer: {
                Text("Press Escape to cancel a recording without pasting. Press Return while holding Right Option to flip, for this dictation only, whether Return is pressed after pasting. Leaving the transcript on the clipboard helps with Screen Sharing and Universal Clipboard, but replaces what you had copied.")
                    .font(.caption).foregroundColor(.secondary)
            }

            LivePreviewSection()

            Section {
                labeledEditor("Instructions for every dictation", text: $userInstructions,
                              placeholder: "e.g. Use British English. Write numbers as digits.")
                labeledEditor("About me", text: $aboutMe,
                              placeholder: "Names, products and terms you use, so they are spelled right.")
            } header: {
                Text("Your instructions")
            } footer: {
                Text("Added to the cleanup prompt whenever text goes through the LLM (a mode matched, or Prompt Refinement is on).")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section {
                ForEach($store.modes) { $mode in
                    HStack {
                        Toggle("", isOn: $mode.enabled).labelsHidden()
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mode.name).fontWeight(.medium)
                            Text(Self.summary(of: mode)).font(.caption).foregroundColor(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("Edit") { editing = mode }
                        Button {
                            store.modes.removeAll { $0.id == mode.id }
                        } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                }
                HStack {
                    Button("Add Mode") {
                        let m = DictationMode(name: "New mode", instructions: "")
                        store.modes.append(m)
                        editing = m
                    }
                    Spacer()
                    Button("Restore Default Modes") { store.modes = DictationMode.defaults }
                }
            } header: {
                Text("Modes")
            } footer: {
                Text("A mode rewrites your dictation with its own instructions when you dictate into one of its apps or websites. A website match wins over an app match. Modes use the LLM from Read Aloud settings; if it can't be reached, the raw transcript is pasted. Website matching asks once for permission to control your browser.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { mode in
            ModeEditor(mode: mode) { updated in
                if let i = store.modes.firstIndex(where: { $0.id == updated.id }) { store.modes[i] = updated }
                editing = nil
            } onCancel: { editing = nil }
        }
    }

    private func labeledEditor(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            TextEditor(text: text).font(.body).frame(minHeight: 54)
                .overlay(alignment: .topLeading) {
                    if text.wrappedValue.isEmpty {
                        Text(placeholder).foregroundColor(.secondary).padding(.leading, 5).allowsHitTesting(false)
                    }
                }
        }
    }

    static func summary(of mode: DictationMode) -> String {
        let apps = mode.bundleIDs.map(appName(for:))
        let parts = apps + mode.domains
        return parts.isEmpty ? "No apps or websites yet" : parts.joined(separator: ", ")
    }

    /// Names for the default modes' apps, shown even when the app isn't installed.
    private static let knownAppNames: [String: String] = [
        "com.todesktop.230313mzl4w4u92": "Cursor", "com.exafunction.windsurf": "Windsurf",
        "com.jetbrains.intellij": "IntelliJ IDEA", "dev.zed.Zed": "Zed", "com.microsoft.VSCode": "Visual Studio Code",
        "com.apple.dt.Xcode": "Xcode", "com.superhuman.electron": "Superhuman", "net.shinyfrog.bear": "Bear",
        "md.obsidian": "Obsidian", "com.hnc.Discord": "Discord", "ru.keepcoder.Telegram": "Telegram",
        "net.whatsapp.WhatsApp": "WhatsApp", "com.tinyspeck.slackmacgap": "Slack", "com.microsoft.Outlook": "Microsoft Outlook",
    ]

    static func appName(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return knownAppNames[bundleID] ?? bundleID
        }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}

private struct ModeEditor: View {
    @State var mode: DictationMode
    @State private var domainsText: String
    let onSave: (DictationMode) -> Void
    let onCancel: () -> Void

    init(mode: DictationMode, onSave: @escaping (DictationMode) -> Void, onCancel: @escaping () -> Void) {
        _mode = State(initialValue: mode)
        _domainsText = State(initialValue: mode.domains.joined(separator: ", "))
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                TextField("Name", text: $mode.name)
                Toggle("Enabled", isOn: $mode.enabled)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Instructions")
                    TextEditor(text: $mode.instructions).font(.body).frame(minHeight: 90)
                }
                Toggle("Use only these instructions (replace the default cleanup rules)", isOn: $mode.overrideDefault)
                Picker("Translate into", selection: Binding(
                    get: { mode.translateTo ?? "\u{0}" },
                    set: { mode.translateTo = $0 == "\u{0}" ? nil : $0 }
                )) {
                    Text("Use global setting").tag("\u{0}")
                    Text("Don't translate").tag("")
                    ForEach(DictationSettingsView.translationLanguages, id: \.self) { Text($0).tag($0) }
                }
                Picker("Press Return after pasting", selection: $mode.autoEnter) {
                    Text("Use global setting").tag(AutoEnter.inherit)
                    Text("Always").tag(AutoEnter.on)
                    Text("Never").tag(AutoEnter.off)
                }

                Section("Apps") {
                    ForEach(mode.bundleIDs, id: \.self) { id in
                        HStack {
                            Text(DictationSettingsView.appName(for: id))
                            Text(id).font(.caption).foregroundColor(.secondary)
                            Spacer()
                            Button { mode.bundleIDs.removeAll { $0 == id } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                        }
                    }
                    HStack {
                        Menu("Add Running App") {
                            ForEach(runningApps(), id: \.bundleIdentifier) { app in
                                Button(app.localizedName ?? app.bundleIdentifier ?? "?") { add(app.bundleIdentifier) }
                            }
                        }
                        Button("Choose App…", action: chooseApp)
                    }
                }

                Section {
                    TextField("chatgpt.com, mail.google.com", text: $domainsText)
                } header: {
                    Text("Websites")
                } footer: {
                    Text("Comma-separated. Subdomains match too. Works in Safari, Chrome, Arc, Brave, Edge, Vivaldi and Opera.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save") {
                    mode.domains = domainsText.split(separator: ",")
                        .map { DictationModeMatcher.normalizeDomain(String($0)) }
                        .filter { !$0.isEmpty }
                    onSave(mode)
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 560, height: 620)
    }

    private func add(_ bundleID: String?) {
        guard let bundleID, !mode.bundleIDs.contains(bundleID) else { return }
        mode.bundleIDs.append(bundleID)
    }

    private func runningApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { add(Bundle(url: url)?.bundleIdentifier) }
    }
}

/// Live text in the recording overlay, from Nemotron-560 streaming. The paste still uses the normal transcription.
struct LivePreviewSection: View {
    @AppStorage(LiveTranscriber.enabledKey) private var enabled = false
    @ObservedObject private var live = LiveTranscriber.shared

    var body: some View {
        Section {
            Toggle("Show live text while recording", isOn: $enabled)
                .onChange(of: enabled) { on in
                    if on { Task { await live.prepare() } } else { live.unload() }
                }
            if enabled { status }
        } header: {
            Text("Live Preview")
        } footer: {
            Text("Shows your words in the recording overlay as you speak, using the Nemotron streaming model (about 600 MB download, kept in memory while this is on). What gets pasted still comes from your chosen transcription model.")
                .font(.caption).foregroundColor(.secondary)
        }
    }

    @ViewBuilder private var status: some View {
        switch live.state {
        case .ready:
            Label("Ready", systemImage: "checkmark.circle").foregroundColor(.secondary)
        case .loading:
            HStack {
                ProgressView().controlSize(.small)
                Text(live.isDownloaded ? "Loading the model…" : "Downloading the model (about 600 MB)…")
                    .foregroundColor(.secondary)
            }
        case .failed(let message):
            HStack {
                Text(message).font(.caption).foregroundColor(.red)
                Spacer()
                Button("Try Again") { Task { await live.prepare() } }
            }
        case .notDownloaded:
            Button("Load Model") { Task { await live.prepare() } }
        }
    }
}
