import Cocoa
import SwiftUI
import SharedModels

// MARK: - Overlay State

enum OpenClawOverlayState {
    case hidden
    case connecting   // Bluetooth mic warming up — don't speak yet
    case listening
    case processing
    case streaming
    case complete
    case error
}

// MARK: - ViewModel

class OpenClawOverlayViewModel: ObservableObject {
    @Published var state: OpenClawOverlayState = .hidden
    @Published var responseText: String = ""
    /// The answer as it is read aloud, one entry per spoken sentence.
    @Published var sentences: [String] = []
    /// The sentence being read, or nil before reading starts and after it ends.
    @Published var spokenIndex: Int?
    /// What OpenClaw is doing while the overlay waits for the answer.
    @Published var stage: String = "Transcribing"
    @Published var isPaused = false
    @Published var isMuted = UserDefaults.standard.bool(forKey: "openClaw.muted")
    /// The question of the answer on screen, for the Markdown export.
    var question = ""
    var onPlayPause: (() -> Void)?
    var onMuteToggled: ((Bool) -> Void)?
    var onExportMarkdown: (() -> Void)?
    @Published var errorText: String = ""
    @Published var isPinned: Bool = false
    @Published var isTTSPlaying: Bool = false
    @Published var showCopied: Bool = false
    @Published var elapsedSeconds: Int = 0

    var isHovered: Bool = false
    var onDismiss: (() -> Void)?
    var onCancel: (() -> Void)?

    private var autoDismissTimer: Timer?
    private var recordingTimer: Timer?

    func show(state: OpenClawOverlayState) {
        cancelAutoDismiss()
        let wasListening = self.state == .listening
        let wasProcessing = self.state == .processing
        self.state = state
        if state == .listening {
            if !wasListening {
                responseText = ""
                isPaused = false
                sentences = []
                spokenIndex = nil
                errorText = ""
                isPinned = false
                startRecordingTimer()
            }
        } else if state == .connecting {
            responseText = ""
            sentences = []
            spokenIndex = nil
            errorText = ""
            isPinned = false
            stopRecordingTimer()
        } else if state == .processing {
            // The timer now counts the wait for the answer.
            if !wasProcessing { startRecordingTimer() }
        } else {
            stopRecordingTimer()
        }
    }

    func updateResponse(_ text: String, sentences: [String]) {
        // Publish only real changes: every assignment re-renders all rows.
        if responseText != text { responseText = text }
        if self.sentences != sentences { self.sentences = sentences }
        if state != .streaming && state != .complete { state = .streaming }
    }

    /// Without speech the view follows the text as it streams in; with speech it follows the voice.
    var readsAloud: Bool {
        (ProcessInfo.processInfo.environment["OPENCLAW_AUTO_TTS"] ?? "true").lowercased() != "false"
    }

    /// Code isn't read aloud and isn't shown in the sentence view; Copy still copies it.
    var hasUnspokenCode: Bool { responseText.contains("```") }

    func complete(question: String) {
        self.question = question
        state = .complete
        scheduleAutoDismissIfNeeded()
    }

    func showError(_ message: String) {
        errorText = message
        state = .error
        scheduleAutoDismissIfNeeded()
    }

    func dismiss() {
        cancelAutoDismiss()
        stopRecordingTimer()
        state = .hidden
        responseText = ""
        errorText = ""
        isPinned = false
        isHovered = false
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

    func pin() {
        isPinned = true
        cancelAutoDismiss()
    }

    func ttsStarted() {
        isTTSPlaying = true
        cancelAutoDismiss()
    }

    func ttsFinished() {
        isTTSPlaying = false
        isPaused = false
        spokenIndex = nil
        if state == .complete || state == .error {
            scheduleAutoDismissIfNeeded()
        }
    }

    func copyResponse() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(responseText, forType: .string)
        showCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.showCopied = false
        }
    }

    func mouseEntered() {
        isHovered = true
        cancelAutoDismiss()
    }

    func mouseExited() {
        isHovered = false
        if !isPinned && (state == .complete || state == .error) {
            scheduleAutoDismissIfNeeded()
        }
    }

    private func scheduleAutoDismissIfNeeded() {
        if isPinned || isHovered || isTTSPlaying { return }
        cancelAutoDismiss()
        autoDismissTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            if !self.isPinned && !self.isHovered && !self.isTTSPlaying {
                self.dismiss()
            }
        }
    }

    private func cancelAutoDismiss() {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
    }
}

// MARK: - Waveform Icon

struct WaveformIcon: View {
    var body: some View {
        GeometryReader { geo in
            let barWidth = geo.size.width * 0.22
            let spacing = geo.size.width * 0.11
            let totalWidth = 3 * barWidth + 2 * spacing
            let startX = (geo.size.width - totalWidth) / 2
            let heights: [CGFloat] = [0.55, 0.85, 0.55]

            ForEach(0..<3, id: \.self) { i in
                let h = geo.size.height * heights[i]
                let x = startX + CGFloat(i) * (barWidth + spacing)
                let y = (geo.size.height - h) / 2
                RoundedRectangle(cornerRadius: barWidth / 2)
                    .frame(width: barWidth, height: h)
                    .offset(x: x, y: y)
            }
        }
        .foregroundColor(.secondary)
    }
}

// MARK: - SwiftUI View

struct OpenClawOverlayView: View {
    @ObservedObject var viewModel: OpenClawOverlayViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header: same layout and buttons as Read Aloud
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 20, height: 20)
                Text("OpenClaw")
                    .font(.system(size: 13, weight: .semibold))

                Spacer()

                stateIndicator

                if viewModel.isPinned {
                    Image(systemName: "pin.fill")
                        .foregroundColor(.secondary)
                        .font(.system(size: 10))
                }

                if viewModel.isTTSPlaying {
                    headerButton(viewModel.isPaused ? "play.fill" : "pause.fill",
                                 help: viewModel.isPaused ? "Resume speaking" : "Pause speaking") {
                        viewModel.onPlayPause?()
                    }
                }

                if viewModel.readsAloud && (viewModel.state == .streaming || viewModel.state == .complete) {
                    headerButton(viewModel.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                 color: viewModel.isMuted ? .orange : .secondary,
                                 help: viewModel.isMuted ? "Unmute spoken audio" : "Mute spoken audio (text continues)") {
                        viewModel.isMuted.toggle()
                        viewModel.onMuteToggled?(viewModel.isMuted)
                    }
                }

                if viewModel.state == .streaming || viewModel.state == .complete {
                    headerButton(viewModel.showCopied ? "checkmark" : "doc.on.doc",
                                 color: viewModel.showCopied ? .green : .secondary,
                                 help: "Copy the full answer") {
                        viewModel.copyResponse()
                    }
                    headerButton("arrow.down.doc",
                                 color: viewModel.state == .complete ? .secondary : .secondary.opacity(0.3),
                                 help: "Export question and answer as Markdown") {
                        viewModel.onExportMarkdown?()
                    }
                    .disabled(viewModel.state != .complete)
                }

                headerButton("xmark.circle.fill", size: 14, help: "Stop and close") {
                    viewModel.onCancel?()
                    viewModel.dismiss()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            // Content
            Group {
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
                        Text("Listening...")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(viewModel.formattedElapsedTime)
                            .font(.system(size: 18, weight: .medium).monospacedDigit())
                            .foregroundColor(.primary.opacity(0.8))
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)

                case .processing:
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(viewModel.stage + "…")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                            .animation(.easeInOut(duration: 0.2), value: viewModel.stage)
                        Spacer(minLength: 4)
                        if viewModel.elapsedSeconds >= 2 {
                            Text(viewModel.formattedElapsedTime)
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundColor(.secondary.opacity(0.7))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)

                case .streaming, .complete:
                    VStack(spacing: 0) {
                        ScrollViewReader { proxy in
                            ScrollView {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(Array(viewModel.sentences.enumerated()), id: \.offset) { index, sentence in
                                        sentenceRow(index: index, text: sentence)
                                    }
                                    if viewModel.hasUnspokenCode {
                                        Text("Code isn't read aloud. Copy copies the full answer.")
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                            .padding(.top, 6)
                                    }
                                    Color.clear.frame(height: 1).id("responseBottom")
                                }
                                .padding(12)
                            }
                            .onChange(of: viewModel.spokenIndex) { index in
                                guard let index else { return }
                                withAnimation(.easeInOut(duration: 0.3)) {
                                    proxy.scrollTo("oc-\(index)", anchor: .center)
                                }
                            }
                            .onChange(of: viewModel.responseText) { _ in
                                // With speech, the view moves with the voice instead.
                                guard !viewModel.readsAloud else { return }
                                withAnimation {
                                    proxy.scrollTo("responseBottom", anchor: .bottom)
                                }
                            }
                        }

                        Divider()
                        Text("Double-tap Left Option to ask a follow-up")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary.opacity(0.7))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                    }

                case .error:
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text(viewModel.errorText)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 380, height: dynamicHeight)
        .glassBackground()
        .onTapGesture {
            viewModel.pin()
        }
        .onHover { hovering in
            if hovering {
                viewModel.mouseEntered()
            } else {
                viewModel.mouseExited()
            }
        }
    }

    private func headerButton(_ symbol: String, color: Color = .secondary, size: CGFloat = 13,
                              help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundColor(color)
                .font(.system(size: size))
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// Same look as Read Aloud: the sentence being read is highlighted, read ones fade.
    private func sentenceRow(index: Int, text: String) -> some View {
        let spoken = viewModel.spokenIndex
        let isActive = index == spoken
        let isPast = spoken.map { index < $0 } ?? false
        let color: Color = spoken == nil ? .primary : (isActive ? .primary : (isPast ? .secondary.opacity(0.45) : .primary.opacity(0.7)))
        return Text(text)
            .font(.system(size: 12))
            .foregroundColor(color)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 2)
            .padding(.horizontal, 4)
            .background(isActive ? Color.accentColor.opacity(0.1) : Color.clear)
            .cornerRadius(4)
            .id("oc-\(index)")
    }

    private var dynamicHeight: CGFloat {
        switch viewModel.state {
        case .hidden: return 0
        case .connecting, .listening, .processing: return 100
        case .error: return 120
        // From the rows, not the raw text: rows already read aloud stay fixed, so the overlay
        // can only grow during an answer.
        case .streaming, .complete:
            let characters = viewModel.sentences.reduce(0) { $0 + $1.count }
            return min(330, max(140, CGFloat(characters / 2) + 100))
        }
    }

    @ViewBuilder
    private var stateIndicator: some View {
        switch viewModel.state {
        case .connecting: StateBadge(text: "Connecting", color: .blue)
        case .listening: StateBadge(text: "Listening", color: .red)
        case .processing: StateBadge(text: "Processing", color: .orange)
        case .streaming: StateBadge(text: "Streaming", color: .blue)
        case .complete: StateBadge(text: "Complete", color: .green)
        case .error: StateBadge(text: "Error", color: .orange)
        case .hidden: EmptyView()
        }
    }
}

// MARK: - Overlay Window

class OpenClawOverlayWindow {
    private var panel: NSPanel?
    private var panelResizeObserver: NSObjectProtocol?
    let viewModel = OpenClawOverlayViewModel()
    var onCancel: (() -> Void)?

    init() {
        viewModel.onDismiss = { [weak self] in
            self?.panel?.orderOut(nil)
        }
        viewModel.onCancel = { [weak self] in
            self?.onCancel?()
        }
        viewModel.onExportMarkdown = { [weak self] in
            self?.exportMarkdown()
        }
    }

    func show(state: OpenClawOverlayState) {
        DispatchQueue.main.async { [self] in
            let wasHidden = !(panel?.isVisible ?? false)
            viewModel.show(state: state)
            ensurePanel()
            if wasHidden { repositionPanel() }
            panel?.orderFront(nil)
        }
    }

    func updateResponse(_ text: String, sentences: [String]) {
        DispatchQueue.main.async { [self] in
            viewModel.updateResponse(text, sentences: sentences)
            ensurePanel()
            panel?.orderFront(nil)
        }
    }

    func complete(question: String) {
        DispatchQueue.main.async { [self] in
            viewModel.complete(question: question)
        }
    }

    private func exportMarkdown() {
        let md = "# OpenClaw\n\n**Question:** \(viewModel.question)\n\n\(viewModel.responseText)\n"
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.init(filenameExtension: "md")!]
        savePanel.nameFieldStringValue = "OpenClaw.md"
        savePanel.level = .floating + 1
        savePanel.begin { response in
            guard response == .OK, let url = savePanel.url else { return }
            try? md.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func showError(_ message: String) {
        DispatchQueue.main.async { [self] in
            viewModel.showError(message)
            ensurePanel()
            panel?.orderFront(nil)
        }
    }

    func ttsStarted() {
        DispatchQueue.main.async { [self] in
            viewModel.ttsStarted()
        }
    }

    func ttsFinished() {
        DispatchQueue.main.async { [self] in
            viewModel.ttsFinished()
        }
    }

    func setStage(_ stage: String) {
        DispatchQueue.main.async { [self] in
            viewModel.stage = stage
        }
    }

    func speaking(sentenceIndex: Int) {
        DispatchQueue.main.async { [self] in
            viewModel.spokenIndex = sentenceIndex
        }
    }

    func dismiss() {
        DispatchQueue.main.async { [self] in
            viewModel.dismiss()
        }
    }

    private func ensurePanel() {
        if panel != nil { return }

        let hostingView = NSHostingView(rootView: OpenClawOverlayView(viewModel: viewModel))
        let panel = createGlassPanel(width: 400, height: 300)
        panel.contentView = hostingView

        self.panel = panel
        panel.positionTopCentered()
        panelResizeObserver = observePanelResize(panel) { [weak self] in
            self?.panel?.positionTopCentered()
        }
    }

    private func repositionPanel() {
        panel?.positionTopCentered()
    }
}
