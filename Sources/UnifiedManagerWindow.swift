import Cocoa
import SwiftUI

/// The pages of the Settings window, in sidebar order.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general, audio, accounts, models
    case dictation, dictionary
    case readAloud, claudeCode, draftEditing, openClaw, podcast, callCapture
    case network

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .audio: return "Audio"
        case .accounts: return "Accounts"
        case .models: return "Models"
        case .dictation: return "Dictation"
        case .dictionary: return "Dictionary"
        case .readAloud: return "Read Aloud"
        case .claudeCode: return "Claude Code"
        case .draftEditing: return "Draft Editing"
        case .openClaw: return "OpenClaw"
        case .podcast: return "Podcast"
        case .callCapture: return "Call Capture"
        case .network: return "Network"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .audio: return "speaker.wave.2"
        case .accounts: return "person.crop.circle"
        case .models: return "cpu"
        case .dictation: return "mic"
        case .dictionary: return "character.book.closed"
        case .readAloud: return "book"
        case .claudeCode: return "terminal"
        case .draftEditing: return "doc.text"
        case .openClaw: return "bubble.left.and.bubble.right"
        case .podcast: return "radio"
        case .callCapture: return "phone"
        case .network: return "network"
        }
    }

    /// Sidebar groups: app-wide setup, dictation, then one page per feature.
    static let groups: [[SettingsPage]] = [
        [.general, .audio, .accounts, .models],
        [.dictation, .dictionary],
        [.readAloud, .claudeCode, .draftEditing, .openClaw, .podcast, .callCapture],
        [.network],
    ]

    @MainActor @ViewBuilder var content: some View {
        switch self {
        case .general: Form { StartupSection(); ShortcutKeysSection(); OptionKeySection() }.formStyle(.grouped)
        case .audio: Form { AudioDevicesSection(); AudioWhileRecordingSection() }.formStyle(.grouped)
        case .accounts: Form { HuggingFaceSection(); LLMServerSection(); WebSearchKeySection() }.formStyle(.grouped)
        case .models: ModelsSettingsView()
        case .dictation: DictationSettingsView()
        case .dictionary: DictionarySettingsView()
        case .readAloud: Form { ReadAloudVoiceSection(); ReadAloudAnswersSection() }.formStyle(.grouped)
        case .claudeCode: ClaudeSettingsView(part: .claudeCode)
        case .draftEditing: Form { DraftEditingSection() }.formStyle(.grouped)
        case .openClaw: OpenClawSettingsView()
        case .podcast: PodcastSettingsView()
        case .callCapture: Form { CallCaptureSection() }.formStyle(.grouped)
        case .network: ClaudeSettingsView(part: .network)
        }
    }
}

/// The selected page, so a section can send you to another page ("Sign in under Accounts").
@MainActor
final class SettingsNavigator: ObservableObject {
    static let shared = SettingsNavigator()
    @Published var page: SettingsPage = .general
}

struct SettingsRootView: View {
    @ObservedObject private var navigator = SettingsNavigator.shared

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { navigator.page }, set: { if let p = $0 { navigator.page = p } })) {
                ForEach(SettingsPage.groups, id: \.first) { group in
                    Section {
                        ForEach(group) { page in
                            Label(page.title, systemImage: page.symbol).tag(page)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            navigator.page.content
                .id(navigator.page)
                .navigationTitle(navigator.page.title)
        }
    }
}

final class UnifiedManagerWindow: NSWindowController {
    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 720),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Murmur Settings"
        window.minSize = NSSize(width: 720, height: 520)
        window.contentViewController = NSHostingController(rootView: SettingsRootView())
        window.setContentSize(NSSize(width: 900, height: 720))
        window.setFrameAutosaveName("MurmurSettings")
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func showWindow(page: SettingsPage? = nil) {
        if let page { SettingsNavigator.shared.page = page }
        if window?.isVisible == false { window?.center() }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Stats lives in its own window, opened from the menu bar next to History.
final class StatsWindow: NSWindowController {
    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Murmur Stats"
        window.contentViewController = NSHostingController(rootView: DictationStatsView())
        window.setContentSize(NSSize(width: 640, height: 560))
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        if window?.isVisible == false { window?.center() }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
