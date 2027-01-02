import AppKit
import SwiftUI
import SharedModels
import UniformTypeIdentifiers

struct DictationSettingsView: View {
    @AppStorage("stt.language") private var language = "en"
    @AppStorage("stt.leaveOnClipboard") private var leaveOnClipboard = false
    @AppStorage("ptt.stt.sendReturn") private var sendReturn = true
    @AppStorage("ptt.stt.promptRefinement") private var promptRefinement = false
    @AppStorage("ptt.maxRecordingSeconds") private var maxRecordingSeconds = 300
    @AppStorage("ptt.cursorAnchoredOverlay") private var cursorAnchoredOverlay = false
    @AppStorage("ptt.autoStopAfterSilence") private var autoStopAfterSilence = false
    @AppStorage("ptt.silenceTimeoutSeconds") private var silenceTimeoutSeconds: Double = 5.0
    @AppStorage(AppDelegate.backtrackKey) private var backtrack = true
    @AppStorage(AppDelegate.removeFillersKey) private var removeFillers = true
    @AppStorage(AppDelegate.keepCancelledKey) private var keepCancelled = false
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
                Picker("Maximum length", selection: $maxRecordingSeconds) {
                    Text("3 minutes").tag(180)
                    Text("5 minutes").tag(300)
                    Text("10 minutes").tag(600)
                    Text("Unlimited").tag(0)
                }
                Toggle("Stop after silence", isOn: $autoStopAfterSilence)
                if autoStopAfterSilence {
                    HStack {
                        Text("Silence timeout")
                        Slider(value: $silenceTimeoutSeconds, in: 1.0...10.0, step: 0.5)
                        Text(String(format: "%.1f s", silenceTimeoutSeconds))
                            .monospacedDigit().foregroundColor(.secondary).frame(width: 44, alignment: .trailing)
                    }
                }
                Toggle("Skip long pauses before transcribing", isOn: $trimSilence)
                LivePreviewRow()
                Toggle("Show a small indicator at the text cursor instead of the overlay", isOn: $cursorAnchoredOverlay)
            } header: {
                Text("Recording")
            } footer: {
                SettingsFooter {
                    caption("Live text uses the Nemotron model from Models; what gets pasted still comes from your speech recognition model.")
                }
            }

            Section {
                Toggle("Press Return after pasting", isOn: $sendReturn)
                Toggle("Leave the transcript on the clipboard", isOn: $leaveOnClipboard)
                Toggle("Keep dictations I cancel with Escape in History", isOn: $keepCancelled)
            } header: {
                Text("Pasting")
            } footer: {
                SettingsFooter {
                    caption("Hold Right Option and press Return to flip the Return setting for one dictation; modes can also set it per app. Leaving the transcript on the clipboard helps with Screen Sharing and Universal Clipboard, but replaces what you had copied. Escape stops any dictation, reading or cleanup; nothing is pasted, and a cancelled dictation is dropped unless you keep it, in which case it's transcribed in the background and saved to History only.")
                }
            }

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
                SettingsFooter {
                    caption("Language is used by WhisperKit; Parakeet v3 detects its 25 European languages by itself, Parakeet v2 is English only. Translation uses the LLM from Accounts; modes can choose their own target.")
                }
            }

            Section {
                Toggle("Say \u{201C}scratch that\u{201D} to drop the sentence before it", isOn: $backtrack)
                Toggle("Remove um, uh, hmm and \u{00E4}hm", isOn: $removeFillers)
                Toggle("Clean up dictations longer than 5 seconds with the LLM", isOn: $promptRefinement)
                labeledEditor("Instructions for every cleanup", text: $userInstructions,
                              placeholder: "e.g. Use British English. Write numbers as digits.")
                labeledEditor("About me", text: $aboutMe,
                              placeholder: "Names, products and terms you use, so they are spelled right.")
            } header: {
                Text("Cleanup")
            } footer: {
                SettingsFooter {
                    caption("Filler sounds are removed on this Mac, without the LLM; words that can mean something, like \u{201C}so\u{201D} or \u{201C}mhm\u{201D}, stay. The LLM cleanup from Accounts runs when a mode matches, a translation is set, or the long-dictation cleanup is on. It also removes filler words, fixes punctuation and follows your instructions.")
                }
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
                SettingsFooter {
                    Text("A mode rewrites your dictation with its own instructions when you dictate into one of its apps or websites. A website match wins over an app match. Modes use the LLM from Accounts; if it can't be reached, the raw transcript is pasted. Website matching asks once for permission to control your browser. While recording, press Option+Tab to step through the modes (and \u{201C}No mode\u{201D}) for that one dictation. With the cleanup, the LLM also gets the app\u{2019}s name and the window title (the page title in a browser); the selected text and the clipboard only for modes that turn them on.")
                        .font(.caption).foregroundColor(.secondary)
                }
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

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundColor(.secondary)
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
    @State private var llmModels: [String] = []
    @State private var skills: [SkillInfo] = []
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
                Picker("LLM model", selection: Binding(
                    get: { mode.llmModel ?? "" },
                    set: { mode.llmModel = $0.isEmpty ? nil : $0 }
                )) {
                    Text("Use the model from Accounts").tag("")
                    if let current = mode.llmModel, !current.isEmpty, !llmModels.contains(current) {
                        Text("\(current) (not on the server)").tag(current)
                    }
                    ForEach(llmModels, id: \.self) { Text($0).tag($0) }
                }
                Toggle("Give the cleanup the selected text", isOn: Binding(
                    get: { mode.includeSelection == true }, set: { mode.includeSelection = $0 }))
                Toggle("Give the cleanup the clipboard", isOn: Binding(
                    get: { mode.includeClipboard == true }, set: { mode.includeClipboard = $0 }))
                Picker("Press Return after pasting", selection: $mode.autoEnter) {
                    Text("Use global setting").tag(AutoEnter.inherit)
                    Text("Always").tag(AutoEnter.on)
                    Text("Never").tag(AutoEnter.off)
                }

                SkillSection(mode: $mode, skills: skills)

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
                    SettingsFooter {
                        Text("Comma-separated. Subdomains match too. Works in Safari, Chrome, Arc, Brave, Edge, Vivaldi and Opera.")
                            .font(.caption).foregroundColor(.secondary)
                    }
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
        .frame(width: 560, height: 680)
        .task { llmModels = await LLMClient.listModels(baseURL: UserDefaults.standard.string(forKey: "readAloud.ollamaURL") ?? "") }
        .task { skills = await Task.detached { SkillCatalog.discover() }.value }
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
struct LivePreviewRow: View {
    @AppStorage(LiveTranscriber.enabledKey) private var enabled = false
    @ObservedObject private var live = LiveTranscriber.shared

    var body: some View {
        Toggle("Show live text while recording", isOn: $enabled)
            .onChange(of: enabled) { on in
                if on { Task { await live.prepare() } } else { live.unload() }
            }
        if enabled && !isReady { LiveModelStatus() }
    }

    private var isReady: Bool {
        if case .ready = live.state { return true }
        return false
    }
}

/// The Nemotron model's state, with the action that fits it.
struct LiveModelStatus: View {
    @ObservedObject private var live = LiveTranscriber.shared

    var body: some View {
        switch live.state {
        case .ready:
            Label("Loaded", systemImage: "checkmark.circle.fill").foregroundColor(.green)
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
            HStack {
                Text(live.isDownloaded ? "Downloaded, not loaded" : "Not downloaded (about 600 MB)").foregroundColor(.secondary)
                Spacer()
                Button(live.isDownloaded ? "Load" : "Download") { Task { await live.prepare() } }
            }
        }
    }
}

/// Picks an agent skill for a mode, the reference files that go along, and its checker script.
private struct SkillSection: View {
    @Binding var mode: DictationMode
    let skills: [SkillInfo]

    private var selected: SkillInfo? { skills.first { $0.folder.path == mode.skill?.folder } }

    var body: some View {
        Section {
            Picker("Skill", selection: Binding(
                get: { mode.skill?.folder ?? "" },
                set: { mode.skill = $0.isEmpty ? nil : ModeSkill(folder: $0) }
            )) {
                Text("None").tag("")
                if let folder = mode.skill?.folder, selected == nil {
                    Text("\(URL(fileURLWithPath: folder).lastPathComponent) (not found)").tag(folder)
                }
                ForEach(skills) { skill in
                    let shared = skills.filter { $0.name == skill.name }.count > 1
                    Text(shared ? "\(skill.name) (\(skill.source))" : skill.name).tag(skill.folder.path)
                }
            }
            if let skill = selected {
                if !skill.description.isEmpty {
                    Text(skill.description).font(.caption).foregroundColor(.secondary).lineLimit(3)
                }
                if !skill.references.isEmpty {
                    DisclosureGroup("Files to send along (\(mode.skill?.references.count ?? 0) of \(skill.references.count))") {
                        ForEach(skill.references, id: \.self) { file in
                            Toggle(isOn: referenceBinding(file)) {
                                HStack {
                                    Text(file)
                                    Spacer()
                                    Text(Self.size(of: skill.folder.appendingPathComponent(file)))
                                        .font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
                Text("Adds about \(promptTokens(skill)) tokens to each dictation's prompt.")
                    .font(.caption).foregroundColor(.secondary)
                Picker("Check the draft with", selection: Binding(
                    get: { mode.skill?.checkScript ?? "" },
                    set: { mode.skill?.checkScript = $0.isEmpty ? nil : $0 }
                )) {
                    Text("Don't check").tag("")
                    ForEach(skill.scripts, id: \.self) { Text($0).tag($0) }
                }
                .disabled(skill.scripts.isEmpty)
                if mode.skill?.checkScript != nil {
                    TextField("Arguments", text: Binding(
                        get: { mode.skill?.checkArguments.joined(separator: " ") ?? "" },
                        set: { mode.skill?.checkArguments = $0.split(separator: " ").map(String.init) }
                    ))
                }
            }
        } header: {
            Text("Skill")
        } footer: {
            SettingsFooter {
                Text("""
                A skill's instructions (its SKILL.md) shape this mode's text. With a check, Murmur runs the \
                script on every draft with the text on standard input. Exit code 1 with output means \
                findings, and the LLM gets one round to fix them. Scripts run on your Mac, up to 10 seconds.
                """)
                .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private func referenceBinding(_ file: String) -> Binding<Bool> {
        Binding(
            get: { mode.skill?.references.contains(file) == true },
            set: { on in
                guard var skill = mode.skill else { return }
                skill.references.removeAll { $0 == file }
                if on { skill.references.append(file) }
                mode.skill = skill
            }
        )
    }

    private func promptTokens(_ skill: SkillInfo) -> Int {
        let files = ["SKILL.md"] + (mode.skill?.references ?? [])
        let bytes = files.reduce(0) { $0 + Self.bytes(of: skill.folder.appendingPathComponent($1)) }
        return (bytes / 4 / 100) * 100
    }

    private static func bytes(of url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    private static func size(of url: URL) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes(of: url)), countStyle: .file)
    }
}
