import Cocoa
import SwiftUI

enum ManagerTab: Int {
    case general = 0
    case settings = 1
    case shortcuts = 2
    case audioDevices = 3
    case openClaw = 4
    case podcast = 5
    case readAloud = 6
    case claude = 7
    case dictation = 8
    case stats = 9
    case dictionary = 10
}

class UnifiedManagerWindow: NSWindowController {
    private var tabViewController: NSTabViewController!
    private var generalViewController: GeneralSettingsViewController?
    private var shortcutsViewController: ShortcutsSettingsViewController?
    private var audioDevicesViewController: AudioDevicesViewController?
    private var openClawViewController: OpenClawSettingsViewController?
    private var podcastViewController: PodcastSettingsViewController?
    private var readAloudViewController: ReadAloudSettingsViewController?
    private var claudeViewController: ClaudeSettingsViewController?

    override init(window: NSWindow?) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 850, height: 750),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Murmur"
        window.minSize = NSSize(width: 600, height: 550)

        super.init(window: window)

        setupTabView()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupTabView() {
        tabViewController = NSTabViewController()
        tabViewController.tabStyle = .toolbar

        // General Tab
        generalViewController = GeneralSettingsViewController()
        let generalTab = NSTabViewItem(viewController: generalViewController!)
        generalTab.label = "General"
        generalTab.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "General")
        tabViewController.addTabViewItem(generalTab)

        // Settings Tab. Host SettingsView directly rather than building a
        // whole NSWindow and stealing its content view: that detached the
        // hosting controller's view from its own window (breaking responder
        // and appearance containment) behind three force unwraps, and left the
        // orphaned window alive for the process lifetime.
        let settingsViewController = NSHostingController(rootView: SettingsView())
        let settingsTab = NSTabViewItem(viewController: settingsViewController)
        settingsTab.label = "Settings"
        settingsTab.image = NSImage(systemSymbolName: "gear", accessibilityDescription: "Settings")
        tabViewController.addTabViewItem(settingsTab)

        // Shortcuts Tab
        shortcutsViewController = ShortcutsSettingsViewController()
        let shortcutsTab = NSTabViewItem(viewController: shortcutsViewController!)
        shortcutsTab.label = "Shortcuts"
        shortcutsTab.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "Shortcuts")
        tabViewController.addTabViewItem(shortcutsTab)

        // Audio Devices Tab
        audioDevicesViewController = AudioDevicesViewController()
        let audioDevicesTab = NSTabViewItem(viewController: audioDevicesViewController!)
        audioDevicesTab.label = "Audio Devices"
        audioDevicesTab.image = NSImage(systemSymbolName: "speaker.wave.2", accessibilityDescription: "Audio Devices")
        tabViewController.addTabViewItem(audioDevicesTab)

        // OpenClaw Tab
        openClawViewController = OpenClawSettingsViewController()
        let openClawTab = NSTabViewItem(viewController: openClawViewController!)
        openClawTab.label = "OpenClaw"
        openClawTab.image = NSImage(systemSymbolName: "network", accessibilityDescription: "OpenClaw")
        tabViewController.addTabViewItem(openClawTab)

        // Podcast Tab
        podcastViewController = PodcastSettingsViewController()
        let podcastTab = NSTabViewItem(viewController: podcastViewController!)
        podcastTab.label = "Podcast"
        podcastTab.image = NSImage(systemSymbolName: "radio", accessibilityDescription: "Podcast")
        tabViewController.addTabViewItem(podcastTab)

        // Read Aloud Tab
        readAloudViewController = ReadAloudSettingsViewController()
        let readAloudTab = NSTabViewItem(viewController: readAloudViewController!)
        readAloudTab.label = "Read Aloud"
        readAloudTab.image = NSImage(systemSymbolName: "book.fill", accessibilityDescription: "Read Aloud")
        tabViewController.addTabViewItem(readAloudTab)

        // Claude Tab
        claudeViewController = ClaudeSettingsViewController()
        let claudeTab = NSTabViewItem(viewController: claudeViewController!)
        claudeTab.label = "Claude"
        claudeTab.image = NSImage(systemSymbolName: "terminal.fill", accessibilityDescription: "Claude")
        tabViewController.addTabViewItem(claudeTab)

        // Dictation Tab: language, recording behaviour, instructions and modes
        let dictationTab = NSTabViewItem(viewController: NSHostingController(rootView: DictationSettingsView()))
        dictationTab.label = "Dictation"
        dictationTab.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: "Dictation")
        tabViewController.addTabViewItem(dictationTab)

        // Stats Tab
        let statsTab = NSTabViewItem(viewController: NSHostingController(rootView: DictationStatsView()))
        statsTab.label = "Stats"
        statsTab.image = NSImage(systemSymbolName: "chart.bar", accessibilityDescription: "Stats")
        tabViewController.addTabViewItem(statsTab)

        // Dictionary Tab: words, snippets, learned suggestions
        let dictionaryTab = NSTabViewItem(viewController: NSHostingController(rootView: DictionarySettingsView()))
        dictionaryTab.label = "Dictionary"
        dictionaryTab.image = NSImage(systemSymbolName: "character.book.closed", accessibilityDescription: "Dictionary")
        tabViewController.addTabViewItem(dictionaryTab)

        window?.contentViewController = tabViewController
    }

    func showWindow(tab: ManagerTab? = nil) {
        if let tab = tab {
            tabViewController.selectedTabViewItemIndex = tab.rawValue
        }

        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
