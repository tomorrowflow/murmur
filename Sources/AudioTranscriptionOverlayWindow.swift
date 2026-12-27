import Cocoa
import SwiftUI
import Combine

// MARK: - Overlay State

enum AudioTranscriptionOverlayState {
    case hidden
    case connecting   // Bluetooth mic warming up — don't speak yet
    case listening
    case transcribing
    case refining
    case error
}

// MARK: - ViewModel

class AudioTranscriptionOverlayViewModel: ObservableObject {
    @Published var state: AudioTranscriptionOverlayState = .hidden
    @Published var errorText: String = ""
    @Published var elapsedSeconds: Int = 0
    /// Live preview text while recording; empty when the preview is off.
    @Published var liveText: String = "" {
        didSet { if liveText.isEmpty { liveTextHeight = 0 } }
    }
    /// Tallest the live text has been this dictation; it doesn't shrink, so the overlay doesn't bob
    /// when the shown text jumps to the start of a newer sentence.
    @Published var liveTextHeight: CGFloat = 0
    /// Shown once the user flips Return for this dictation (Option+Return); nil hides the badge.
    @Published var sendsReturn: Bool?
    /// The mode picked with Option+Tab for this dictation; nil hides the chip.
    @Published var modeName: String?
    /// Recording a command-mode instruction rather than a dictation.
    @Published var commandMode = false
    /// Set once per session. The level callback fires ~20 times a second and
    /// used to re-assign the three target properties every time whenever the
    /// icon happened to be nil (the plain hotkey path never sets one), firing
    /// three `objectWillChange` notifications per audio buffer.
    private(set) var didPopulateTarget = false

    func populateTargetOnce(icon: NSImage?, name: String?, windowDetail: String?) {
        guard !didPopulateTarget else { return }
        didPopulateTarget = true
        targetAppIcon = icon
        targetAppName = name
        targetWindowDetail = windowDetail
    }

    func resetTarget() {
        didPopulateTarget = false
        modeName = nil
        targetAppIcon = nil
        targetAppName = nil
        targetWindowDetail = nil
    }

    @Published var targetAppIcon: NSImage?
    @Published var targetAppName: String?
    /// Where the transcription will be pasted — typically the terminal
    /// window's title and/or cwd. When non-nil, a small footer appears on
    /// the overlay so the user can tell which Claude session / window
    /// they're speaking into. Cleared on dismiss so each recording starts
    /// fresh.
    @Published var targetWindowDetail: String?

    var onDismiss: (() -> Void)?
    /// Invoked when the user clicks the X button on the overlay. If set, the
    /// button calls this instead of `dismiss()` directly, giving the owner a
    /// chance to cancel the underlying recording before hiding the panel.
    var onUserClose: (() -> Void)?

    private var autoDismissTimer: Timer?
    private var recordingTimer: Timer?

    func show(state: AudioTranscriptionOverlayState) {
        cancelAutoDismiss()
        let wasListening = self.state == .listening
        self.state = state
        if state == .listening {
            errorText = ""
            if !wasListening {
                liveText = ""
                startRecordingTimer()
            }
        } else if state == .connecting {
            errorText = ""
            stopRecordingTimer()
        } else {
            stopRecordingTimer()
        }
    }

    func showError(_ message: String) {
        errorText = message
        state = .error
        autoDismissTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            self?.dismiss()
        }
    }

    func dismiss() {
        cancelAutoDismiss()
        stopRecordingTimer()
        state = .hidden
        errorText = ""
        resetTarget()
        onDismiss?()
    }

    var formattedElapsedTime: String {
        let minutes = elapsedSeconds / 60
        let seconds = elapsedSeconds % 60
        if minutes > 0 {
            return String(format: "%d:%02d", minutes, seconds)
        } else {
            return "\(seconds)s"
        }
    }

    private func startRecordingTimer() {
        stopRecordingTimer()
        elapsedSeconds = 0
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                self?.elapsedSeconds += 1
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        recordingTimer = timer
    }

    private func stopRecordingTimer() {
        recordingTimer?.invalidate()
        recordingTimer = nil
    }

    private func cancelAutoDismiss() {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
    }
}

// MARK: - SwiftUI View

struct AudioTranscriptionOverlayView: View {
    @ObservedObject var viewModel: AudioTranscriptionOverlayViewModel
    @AppStorage("ptt.stt.promptRefinement") private var promptRefinementEnabled = false

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                AppIconView(icon: viewModel.targetAppIcon, size: 20)

                Text(viewModel.targetAppName ?? "Audio Transcription")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)

                Spacer()

                if let mode = viewModel.modeName, viewModel.state == .listening || viewModel.state == .transcribing {
                    Text(mode)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                        .foregroundColor(.accentColor)
                        .lineLimit(1)
                        .help("Mode for this dictation (Option+Tab to change)")
                }

                if let sends = viewModel.sendsReturn, viewModel.state == .listening || viewModel.state == .transcribing {
                    HStack(spacing: 3) {
                        Image(systemName: "return")
                        if !sends { Image(systemName: "xmark").font(.system(size: 7, weight: .bold)) }
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(sends ? .accentColor : .secondary)
                    .help(sends ? "Will press Return after pasting" : "Won't press Return after pasting")
                }

                stateIndicator

                Button(action: {
                    if let onUserClose = viewModel.onUserClose {
                        onUserClose()
                    } else {
                        viewModel.dismiss()
                    }
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 20, height: 20)
                        .background(.secondary.opacity(0.12))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            // Content
            switch viewModel.state {
            case .hidden:
                EmptyView()

            case .connecting:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Connecting microphone...")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)

            case .listening:
                HStack(spacing: 10) {
                    LiveWaveformView(monitor: AudioLevelMonitor.shared, barCount: 20, color: .red, height: 22)
                        .frame(width: 110, height: 22)
                    Spacer()
                    Text(viewModel.formattedElapsedTime)
                        .font(.system(size: 18, weight: .medium).monospacedDigit())
                        .foregroundColor(.primary.opacity(0.8))
                }
                .padding(.horizontal, 14)
                .padding(.bottom, viewModel.liveText.isEmpty ? 12 : 6)
                liveTextView

            case .transcribing:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Transcribing...")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, viewModel.liveText.isEmpty ? 12 : 6)
                liveTextView

            case .refining:
                HStack(spacing: 8) {
                    Image(systemName: "wand.and.stars")
                        .foregroundColor(.purple)
                        .font(.system(size: 14))
                        .symbolEffect(.pulse)
                    Text("Refining prompt...")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)

            case .error:
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .font(.system(size: 12))
                    Text(viewModel.errorText)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }

            // Target footer — tells the user where the transcription will
            // land. Only shown when we know the target window, so plain
            // idle/error states don't get a misleading footer.
            if let detail = viewModel.targetWindowDetail,
               viewModel.state != .hidden, viewModel.state != .error {
                Divider()
                HStack(spacing: 6) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary.opacity(0.6))
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
            }
        }
        .frame(width: 300)
        .glassBackground()
    }

    /// The newest words stay visible: long text is cut from the front.
    @ViewBuilder
    private var liveTextView: some View {
        if !viewModel.liveText.isEmpty {
            Text(Self.tail(of: viewModel.liveText))
                .font(.system(size: 12))
                .foregroundColor(viewModel.state == .listening ? .primary.opacity(0.85) : .secondary)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { geo in
                    Color.clear.onChange(of: geo.size.height, initial: true) { _, h in
                        if h > viewModel.liveTextHeight { viewModel.liveTextHeight = h }
                    }
                })
                .frame(minHeight: viewModel.liveTextHeight, alignment: .topLeading)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
        }
    }

    /// About six overlay lines of the newest words, starting at a sentence when one begins early
    /// enough, else at a word with "…". (SwiftUI's head truncation only trims the last line.)
    static func tail(of text: String, limit: Int = 260) -> String {
        guard text.count > limit else { return text }
        let cut = text.suffix(limit)
        var i = cut.startIndex
        while let end = cut[i...].firstIndex(where: { ".?!".contains($0) }) {
            let next = cut.index(after: end)
            guard next < cut.endIndex else { break }
            if cut[next] == " ", cut.distance(from: next, to: cut.endIndex) >= 60 {
                return String(cut[cut.index(after: next)...])
            }
            i = next
            if cut.distance(from: cut.startIndex, to: i) > limit / 2 { break }
        }
        let start = cut.firstIndex(of: " ").map { cut.index(after: $0) } ?? cut.startIndex
        return "…" + cut[start...]
    }

    @ViewBuilder
    private var stateIndicator: some View {
        switch viewModel.state {
        case .connecting:
            StateBadge(text: "Connecting", color: .blue)
        case .listening:
            HStack(spacing: 4) {
                Circle()
                    .fill(.red)
                    .frame(width: 6, height: 6)
                Text(viewModel.commandMode ? "Command" : "Recording")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
                if promptRefinementEnabled {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 8))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.red.opacity(0.08))
            .cornerRadius(10)
        case .transcribing:
            StateBadge(text: "Transcribing", color: .orange)
        case .refining:
            StateBadge(text: "Refining", color: .purple)
        case .error:
            StateBadge(text: "Error", color: .orange)
        case .hidden:
            EmptyView()
        }
    }
}

// MARK: - Overlay Window

class AudioTranscriptionOverlayWindow {
    private var panel: NSPanel?
    private var panelResizeObserver: NSObjectProtocol?
    private var hostingView: NSHostingView<AudioTranscriptionOverlayView>?
    private var contentObserver: AnyCancellable?
    let viewModel = AudioTranscriptionOverlayViewModel()

    init() {
        viewModel.onDismiss = { [weak self] in
            self?.panel?.orderOut(nil)
        }
    }

    func show(state: AudioTranscriptionOverlayState) {
        // Run inline when already on main. Hopping through the main queue would
        // queue the panel behind whatever the caller does next — and the PTT path
        // goes straight on to start the audio engine, which stalls main for 1-2s
        // on a Bluetooth mic. The overlay is the user's only confirmation that the
        // double-tap registered; it must not wait on the microphone.
        onMain { [self] in
            let wasHidden = !(panel?.isVisible ?? false)
            viewModel.show(state: state)
            ensurePanel()
            if wasHidden { repositionPanel() }
            panel?.orderFront(nil)
        }
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    func showError(_ message: String) {
        DispatchQueue.main.async { [self] in
            viewModel.showError(message)
            ensurePanel()
            panel?.orderFront(nil)
        }
    }

    func dismiss() {
        DispatchQueue.main.async { [self] in
            viewModel.dismiss()
        }
    }

    private func ensurePanel() {
        if panel != nil { return }

        let hostingView = NSHostingView(rootView: AudioTranscriptionOverlayView(viewModel: viewModel))
        let panel = createGlassPanel(width: 300, height: 100)
        panel.contentView = hostingView
        self.panel = panel
        self.hostingView = hostingView
        // A borderless panel doesn't follow SwiftUI's size by itself: fit it after every change,
        // so live text grows the overlay line by line instead of being squeezed into one line.
        contentObserver = viewModel.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.fitPanelToContent() }
        panel.positionTopCentered()
        panelResizeObserver = observePanelResize(panel) { [weak self] in
            self?.panel?.positionTopCentered()
        }
    }

    private func fitPanelToContent() {
        guard let panel, let hostingView else { return }
        hostingView.layoutSubtreeIfNeeded()
        let size = hostingView.fittingSize
        guard size.height > 0, abs(size.height - panel.frame.height) > 0.5 || abs(size.width - panel.frame.width) > 0.5 else { return }
        panel.setContentSize(size)
        panel.positionTopCentered()
    }

    private func repositionPanel() {
        panel?.positionTopCentered()
    }
}
