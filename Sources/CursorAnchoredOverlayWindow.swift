import Cocoa
import SwiftUI

// MARK: - ViewModel

class CursorAnchoredOverlayViewModel: ObservableObject {
    @Published var isVisible: Bool = false
    @Published var formattedElapsedTime: String = "0s"
    /// A click on the indicator cancels, like Escape.
    var onCancel: (() -> Void)?

    private var elapsedTimer: Timer?
    private var startTime: Date?

    func startTimer() {
        startTime = Date()
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self, let start = self.startTime else { return }
            let elapsed = Int(Date().timeIntervalSince(start))
            if elapsed < 60 {
                self.formattedElapsedTime = "\(elapsed)s"
            } else {
                self.formattedElapsedTime = "\(elapsed / 60):\(String(format: "%02d", elapsed % 60))"
            }
        }
    }

    func stopTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        startTime = nil
        formattedElapsedTime = "0s"
    }
}

// MARK: - SwiftUI View

struct CursorAnchoredOverlayView: View {
    @ObservedObject var viewModel: CursorAnchoredOverlayViewModel

    var body: some View {
        HStack(spacing: 8) {
            LiveWaveformView(monitor: AudioLevelMonitor.shared, barCount: 12, color: .red, height: 18)
                .frame(width: 72, height: 18)
            Text(viewModel.formattedElapsedTime)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundColor(.secondary)
            Spacer()
            Text("esc")
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(.secondary.opacity(0.5))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Color.secondary.opacity(0.1))
                .cornerRadius(3)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(width: 180, height: 36)
        .glassBackground(cornerRadius: 12)
        .contentShape(Rectangle())
        .onTapGesture { viewModel.onCancel?() }
        .help("Click or press Escape to cancel")
    }
}

// MARK: - Overlay Window

class CursorAnchoredOverlayWindow {
    private var panel: NSPanel?
    let viewModel = CursorAnchoredOverlayViewModel()

    /// Shows the indicator under the text cursor. Apps that don't report the cursor
    /// (terminals) get it at the bottom of `fallbackWindow`, where their prompt usually is.
    func show(fallbackWindow: AXUIElement? = nil) {
        DispatchQueue.main.async { [self] in
            let wasVisible = viewModel.isVisible
            viewModel.isVisible = true
            ensurePanel()

            if !wasVisible {
                viewModel.startTimer()
                // Position once when first shown — don't reposition on every audio level update
                if let position = Self.getCursorScreenPosition() {
                    positionNearCursor(position)
                } else if let frame = fallbackWindow.flatMap(Self.screenFrame(of:)) {
                    positionNearCursor(NSPoint(x: frame.midX, y: frame.minY + 60))
                } else {
                    positionCenterBottom()
                }
            }
            panel?.orderFront(nil)
        }
    }

    func dismiss() {
        DispatchQueue.main.async { [self] in
            viewModel.isVisible = false
            viewModel.stopTimer()
            panel?.orderOut(nil)
        }
    }

    // MARK: - Cursor Position Detection

    /// Get the screen position of the text cursor in the focused app via Accessibility API.
    /// Returns the point just below the cursor, or nil if not available.
    static func getCursorScreenPosition() -> NSPoint? {
        guard let element = AXSafe.focusedElement() else { return nil }

        // Try to get cursor bounds via text range
        guard let range = AXSafe.selectedTextRange(element) else { return nil }

        // Query bounds for a 1-char range at cursor position
        var queryRange = CFRange(location: range.location, length: max(range.length, 1))
        guard let queryRangeValue = AXValueCreate(.cfRange, &queryRange) else {
            return nil
        }

        var boundsValue: AnyObject?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            queryRangeValue,
            &boundsValue
        ) == .success else {
            return nil
        }

        var rect = CGRect.zero
        guard AXSafe.unwrap(boundsValue, .cgRect, into: &rect) else {
            return nil
        }

        // AX uses a top-left origin on the primary screen; convert to bottom-left.
        guard let primary = NSScreen.screens.first else { return nil }
        let bottomY = primary.frame.height - rect.maxY - 8  // 8px below the cursor line
        return NSPoint(x: rect.midX, y: bottomY)
    }

    /// A window's frame in AppKit coordinates (bottom-left origin).
    static func screenFrame(of window: AXUIElement) -> NSRect? {
        var position = CGPoint.zero, size = CGSize.zero
        guard AXSafe.value(window, kAXPositionAttribute, .cgPoint, into: &position),
              AXSafe.value(window, kAXSizeAttribute, .cgSize, into: &size),
              let primary = NSScreen.screens.first else { return nil }
        return NSRect(x: position.x, y: primary.frame.height - position.y - size.height, width: size.width, height: size.height)
    }

    // MARK: - Positioning

    private func positionNearCursor(_ point: NSPoint) {
        guard let panel = panel,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
        let panelWidth = panel.frame.width
        let panelHeight = panel.frame.height
        let screenFrame = screen.visibleFrame

        // Center horizontally on cursor, but keep within screen bounds
        var x = point.x - panelWidth / 2
        x = max(screenFrame.minX + 4, min(x, screenFrame.maxX - panelWidth - 4))

        // Position below cursor
        var y = point.y - panelHeight
        // If it would go below screen, put it above the cursor instead
        if y < screenFrame.minY {
            y = point.y + panelHeight + 16
        }

        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func positionCenterBottom() {
        guard let panel = panel, let screen = NSScreen.main else { return }
        let screenFrame = screen.visibleFrame
        let x = (screenFrame.width - panel.frame.width) / 2 + screenFrame.minX
        let y = screenFrame.minY + 80
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func ensurePanel() {
        if panel != nil { return }

        let hostingView = NSHostingView(rootView: CursorAnchoredOverlayView(viewModel: viewModel))

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 180, height: 36),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )

        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false  // a click cancels; dragging would swallow it
        panel.contentView = hostingView
        panel.isReleasedWhenClosed = false

        self.panel = panel
    }
}
