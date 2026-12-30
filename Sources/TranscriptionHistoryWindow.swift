import Cocoa

class TranscriptionHistoryWindow: NSWindowController {
    private var historyViewController: TranscriptionHistoryViewController?
    /// The app that was in front when History opened; it gets focus back on Copy & Close.
    private var previousApp: NSRunningApplication?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "History"
        window.minSize = NSSize(width: 520, height: 360)
        if !window.setFrameUsingName("MurmurHistory") { window.center() }
        window.setFrameAutosaveName("MurmurHistory")

        super.init(window: window)

        let vc = TranscriptionHistoryViewController()
        vc.onDismiss = { [weak self] in self?.closeAndReturn() }
        historyViewController = vc
        window.contentViewController = vc
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showWindow() {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }
        historyViewController?.refreshHistory()
        window?.makeKeyAndOrderFront(nil)
        historyViewController?.focusLatest()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func closeAndReturn() {
        window?.orderOut(nil)
        previousApp?.activate()
        previousApp = nil
    }
}
