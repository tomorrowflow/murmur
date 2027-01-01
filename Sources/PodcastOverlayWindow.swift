import Cocoa
import SwiftUI

// MARK: - ViewModel

class PodcastOverlayViewModel: ObservableObject {
    @Published var state: PodcastState = .idle
    @Published var title: String = ""
    @Published var transcript: [ScriptLine] = [] {
        didSet { rebuildLineIndex() }
    }

    /// id → position in `transcript`, so a row can tell whether it is behind
    /// the active line without scanning the whole transcript twice.
    private var lineIndexByID: [UUID: Int] = [:]

    private func rebuildLineIndex() {
        var map: [UUID: Int] = [:]
        map.reserveCapacity(transcript.count)
        for (index, line) in transcript.enumerated() { map[line.id] = index }
        lineIndexByID = map
    }

    func indexOfLine(id: UUID) -> Int? { lineIndexByID[id] }

    var activeLineIndex: Int? {
        guard let activeLineId = activeLineId else { return nil }
        return lineIndexByID[activeLineId]
    }
    @Published var activeSpeaker: String = ""
    @Published var activeLineId: UUID?
    /// The sentence being spoken within the active line.
    @Published var activeSentence = 0
    @Published var webSearchEnabled: Bool = UserDefaults.standard.bool(forKey: "podcast.webSearchEnabled")
    @Published var progressMessage: String = ""
    @Published var progressPercent: Int = -1
    @Published var chunkProgress: String = ""
    // True when the full podcast audio is available locally and can be exported.
    // Decoupled from state so .disconnected / .error with cached chunks still enable export.
    @Published var canExportAudio: Bool = false
    // True when at least one chunk is cached — enables partial export, replay from start, etc.
    @Published var hasAnyAudio: Bool = false

    @Published var isPaused: Bool = false

    var onDismiss: (() -> Void)?
    var onStop: (() -> Void)?
    var onPlayPause: (() -> Void)?
    var onWebSearchToggled: ((Bool) -> Void)?
    var onExportMarkdown: (() -> Void)?
    var onExportAudio: (() -> Void)?

    func update(state: PodcastState) {
        self.state = state
        // Reset pause when state changes away from playing (e.g. interrupt, buffering)
        if state != .playing {
            isPaused = false
        }
    }

    func updateTitle(_ title: String) {
        self.title = title
    }

    func updateTranscript(_ lines: [ScriptLine]) {
        self.transcript = lines
        if let last = lines.last {
            self.activeSpeaker = last.speaker
        }
    }

    func activateLine(_ lineId: UUID, sentence: Int) {
        self.activeLineId = lineId
        self.activeSentence = sentence
        if let line = transcript.first(where: { $0.id == lineId }) {
            self.activeSpeaker = line.speaker
        }
    }

    func updateProgress(message: String, percent: Int) {
        self.progressMessage = message
        self.progressPercent = percent
    }

    func updateChunkProgress(current: Int, total: Int) {
        if total > 0 {
            self.chunkProgress = "\(current)/\(total)"
        } else {
            self.chunkProgress = ""
        }
    }

    func dismiss() {
        onStop?()
        state = .idle
        transcript = []
        title = ""
        activeSpeaker = ""
        activeLineId = nil
        progressMessage = ""
        progressPercent = -1
        chunkProgress = ""
        onDismiss?()
    }
}

// MARK: - SwiftUI View

struct PodcastOverlayView: View {
    @ObservedObject var viewModel: PodcastOverlayViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                Image(systemName: "radio")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Text("Podcast")
                    .font(.system(size: 13, weight: .semibold))

                Spacer()

                stateBadge

                if viewModel.state == .playing
                    || viewModel.state == .complete
                    || (viewModel.state == .disconnected && viewModel.hasAnyAudio) {
                    Button(action: {
                        viewModel.onPlayPause?()
                    }) {
                        Image(systemName: (viewModel.state == .complete || viewModel.state == .disconnected || viewModel.isPaused) ? "play.fill" : "pause.fill")
                            .foregroundColor(.secondary)
                            .font(.system(size: 13))
                            .frame(width: 28, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help((viewModel.state == .complete || viewModel.state == .disconnected) ? "Replay" : (viewModel.isPaused ? "Resume" : "Pause"))
                }

                // Export buttons — visible once the session is producing audio, or
                // after a disconnect/error if any audio made it to the local cache.
                // Enabled whenever all chunks are cached locally (canExportAudio).
                let showExportRow = viewModel.state == .playing
                    || viewModel.state == .complete
                    || viewModel.state == .buffering
                    || viewModel.state == .listening
                    || viewModel.state == .processingInterrupt
                    || viewModel.state == .disconnected
                    || (viewModel.state.isError && viewModel.hasAnyAudio)
                if showExportRow {
                    Button(action: { viewModel.onExportAudio?() }) {
                        Image(systemName: "arrow.down.doc.fill")
                            .foregroundColor(viewModel.canExportAudio ? .secondary : .secondary.opacity(0.3))
                            .font(.system(size: 13))
                            .frame(width: 28, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.canExportAudio)
                    .help(viewModel.canExportAudio ? "Download full audio" : "Download (waiting for all chunks)")

                    Button(action: { viewModel.onExportMarkdown?() }) {
                        Image(systemName: "arrow.down.doc")
                            .foregroundColor(.secondary)
                            .font(.system(size: 13))
                            .frame(width: 28, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Export transcript as Markdown")
                }

                Button(action: { viewModel.dismiss() }) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                        .font(.system(size: 14))
                        .frame(width: 28, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Stop and close")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            // Title
            if !viewModel.title.isEmpty {
                Text(viewModel.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
            }

            // Content area
            Group {
                switch viewModel.state {
                case .idle:
                    EmptyView()

                case .connecting, .ingesting:
                    progressContent(defaultMessage: viewModel.state == .connecting ? "Connecting..." : "Generating script...")

                case .buffering:
                    if !viewModel.transcript.isEmpty {
                        // Mid-session buffering — show transcript with progress at bottom
                        VStack(spacing: 0) {
                            transcriptView
                            Divider()
                            HStack(spacing: 8) {
                                if viewModel.progressPercent >= 0 {
                                    ProgressView(value: Double(viewModel.progressPercent), total: 100)
                                        .controlSize(.small)
                                        .tint(.blue)
                                        .frame(width: 100)
                                } else {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Text(viewModel.progressMessage.isEmpty ? "Buffering..." : viewModel.progressMessage)
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                        }
                    } else {
                        progressContent(defaultMessage: "Buffering...")
                    }

                case .playing, .complete:
                    VStack(spacing: 0) {
                        transcriptView
                        if viewModel.state == .playing {
                            pttHint
                        }
                    }

                case .listening:
                    VStack(spacing: 0) {
                        transcriptView
                        Divider()
                        listeningIndicator
                    }

                case .processingInterrupt:
                    VStack(spacing: 0) {
                        transcriptView
                        Divider()
                        interruptProgressIndicator
                    }

                case .disconnected:
                    if !viewModel.transcript.isEmpty {
                        VStack(spacing: 0) {
                            transcriptView
                            Divider()
                            disconnectedFooter
                        }
                    } else {
                        disconnectedFooter
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }

                case .error(let msg):
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text(msg)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 380, height: dynamicHeight)
        .glassBackground()
    }

    // MARK: - Transcript

    private var transcriptView: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(viewModel.transcript) { line in
                        if line.isInterruptMarker {
                            // Interrupt marker
                            HStack(spacing: 6) {
                                Rectangle()
                                    .fill(Color.orange.opacity(0.5))
                                    .frame(height: 1)
                                HStack(spacing: 4) {
                                    Image(systemName: "hand.raised.fill")
                                        .font(.system(size: 9))
                                    Text(line.text)
                                        .font(.system(size: 10, weight: .medium))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                .foregroundColor(.orange)
                                .layoutPriority(1)
                                Rectangle()
                                    .fill(Color.orange.opacity(0.5))
                                    .frame(height: 1)
                            }
                            .padding(.vertical, 4)
                            .padding(.horizontal, 4)
                            .id(line.id)
                        } else {
                            let isActive = line.id == viewModel.activeLineId
                            let isPast = isPastLine(line)
                            HStack(alignment: .top, spacing: 6) {
                                Text(continuesTurn(line) ? "" : line.speaker)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(isActive ? speakerColor(line.speaker) : (isPast ? .secondary.opacity(0.4) : .secondary.opacity(0.6)))
                                    .frame(width: 50, alignment: .trailing)
                                    .padding(.vertical, 2)

                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(Array(line.sentences.enumerated()), id: \.offset) { index, sentence in
                                        sentenceRow(sentence, line: line, index: index, lineIsActive: isActive, lineIsPast: isPast)
                                    }
                                }
                            }
                            .id(line.id)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .onChange(of: activeSentenceID) { id in
                guard let id else { return }
                withAnimation(.easeInOut(duration: 0.3)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .onChange(of: viewModel.transcript.count) { _ in
                // When transcript changes (e.g. interrupt marker added),
                // scroll to the last interrupt marker so it sits at the top
                if let lastMarker = viewModel.transcript.last(where: { $0.isInterruptMarker }),
                   viewModel.state == .processingInterrupt || viewModel.state == .listening {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(lastMarker.id, anchor: .top)
                    }
                }
            }
        }
    }

    private var activeSentenceID: String? {
        viewModel.activeLineId.map { "\($0)-\(viewModel.activeSentence)" }
    }

    /// Only the sentence being spoken is highlighted; those already spoken fade, as in Read Aloud.
    private func sentenceRow(_ text: String, line: ScriptLine, index: Int, lineIsActive: Bool, lineIsPast: Bool) -> some View {
        let isActive = lineIsActive && index == viewModel.activeSentence
        let isPast = lineIsPast || (lineIsActive && index < viewModel.activeSentence)
        return Text(text)
            .font(.system(size: 12))
            .foregroundColor(isActive ? .primary : (isPast ? .secondary.opacity(0.45) : .primary.opacity(0.7)))
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 2)
            .padding(.horizontal, 4)
            .background(isActive ? Color.accentColor.opacity(0.1) : Color.clear)
            .cornerRadius(4)
            .id("\(line.id)-\(index)")
    }

    /// The speaker's name is shown once per turn.
    private func continuesTurn(_ line: ScriptLine) -> Bool {
        guard let index = viewModel.indexOfLine(id: line.id), index > 0 else { return false }
        let previous = viewModel.transcript[index - 1]
        return !previous.isInterruptMarker && previous.speaker == line.speaker
    }

    /// Whether `line` comes before the active one.
    ///
    /// This is called once per rendered row and used to do two linear scans of
    /// the whole transcript each time — quadratic per render on a long
    /// podcast. `viewModel` publishes the active index directly now.
    private func isPastLine(_ line: ScriptLine) -> Bool {
        guard let activeIndex = viewModel.activeLineIndex,
              let lineIndex = viewModel.indexOfLine(id: line.id) else {
            return false
        }
        return lineIndex < activeIndex
    }

    // MARK: - Progress Content

    private func progressContent(defaultMessage: String) -> some View {
        VStack(spacing: 10) {
            if viewModel.progressPercent >= 0 {
                ProgressView(value: Double(viewModel.progressPercent), total: 100)
                    .controlSize(.small)
                    .tint(.blue)
                    .frame(width: 200)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
            Text(viewModel.progressMessage.isEmpty ? defaultMessage : viewModel.progressMessage)
                .foregroundColor(.secondary)
                .font(.system(size: 12))
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Listening / Processing indicators

    private var listeningIndicator: some View {
        ListeningIndicatorView(
            prompt: "Listening...",
            monitor: AudioLevelMonitor.shared
        )
    }

    private var processingIndicator: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Hosts are thinking...")
                .font(.system(size: 12))
                .foregroundColor(.orange)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.05))
    }

    private var interruptProgressIndicator: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                if viewModel.progressPercent >= 0 {
                    ProgressView(value: Double(viewModel.progressPercent), total: 100)
                        .controlSize(.small)
                        .tint(.orange)
                        .frame(width: 100)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(viewModel.progressMessage.isEmpty ? "Hosts are thinking..." : viewModel.progressMessage)
                    .font(.system(size: 11))
                    .foregroundColor(.orange)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.orange.opacity(0.05))
    }

    private var disconnectedFooter: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash")
                .foregroundColor(.orange)
                .font(.system(size: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.canExportAudio
                     ? "Reconnecting… full audio cached locally"
                     : (viewModel.hasAnyAudio
                        ? "Reconnecting… partial audio cached"
                        : "Reconnecting…"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                Text(viewModel.canExportAudio
                     ? "You can export or replay without waiting."
                     : "Playback will resume when the connection comes back.")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary.opacity(0.7))
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.orange.opacity(0.05))
    }

    private var pttHint: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Text("Double-tap Left Option to ask a question")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary.opacity(0.7))
                Spacer()
                Toggle(isOn: Binding(
                    get: { viewModel.webSearchEnabled },
                    set: { newValue in
                        viewModel.webSearchEnabled = newValue
                        viewModel.onWebSearchToggled?(newValue)
                    }
                )) {
                    Image(systemName: "globe")
                        .font(.system(size: 10))
                        .foregroundColor(viewModel.webSearchEnabled ? .accentColor : .secondary.opacity(0.5))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help("Web search on interrupt")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
    }

    // MARK: - Helpers

    private func speakerColor(_ name: String) -> Color {
        if name == viewModel.activeSpeaker {
            return .accentColor
        }
        return .secondary
    }

    private var dynamicHeight: CGFloat {
        switch viewModel.state {
        case .idle: return 0
        case .connecting, .ingesting: return 120
        case .buffering: return viewModel.transcript.isEmpty ? 120 : 340
        case .error: return 130
        case .disconnected: return viewModel.transcript.isEmpty ? 130 : 340
        case .playing, .complete: return 300
        case .listening, .processingInterrupt: return 340
        }
    }

    @ViewBuilder
    private var stateBadge: some View {
        let (text, color) = badgeInfo
        if !text.isEmpty {
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(color)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(color.opacity(0.15))
                .cornerRadius(4)
        }
    }

    private var badgeInfo: (String, Color) {
        switch viewModel.state {
        case .idle: return ("", .clear)
        case .connecting: return ("Connecting", .orange)
        case .ingesting: return ("Scripting", .orange)
        case .buffering: return ("Buffering", .orange)
        case .playing:
            if viewModel.isPaused {
                return ("Paused", .yellow)
            }
            let label = viewModel.chunkProgress.isEmpty ? "Playing" : "Playing \(viewModel.chunkProgress)"
            return (label, .green)
        case .listening: return ("Listening", .red)
        case .processingInterrupt: return ("Processing", .orange)
        case .complete: return ("Complete", .blue)
        case .disconnected: return ("Reconnecting", .orange)
        case .error: return ("Error", .red)
        }
    }
}

// MARK: - Overlay Window

class PodcastOverlayWindow {
    private var panel: NSPanel?
    private var panelResizeObserver: NSObjectProtocol?
    let viewModel = PodcastOverlayViewModel()
    var onStop: (() -> Void)?
    var onPlayPause: (() -> Void)?
    var onExportAudio: (() -> Void)?

    init() {
        viewModel.onDismiss = { [weak self] in
            self?.panel?.orderOut(nil)
        }
        viewModel.onStop = { [weak self] in
            self?.onStop?()
        }
        viewModel.onPlayPause = { [weak self] in
            self?.onPlayPause?()
        }
        viewModel.onExportMarkdown = { [weak self] in
            self?.exportMarkdown()
        }
        viewModel.onExportAudio = { [weak self] in
            self?.onExportAudio?()
        }
    }

    func show(state: PodcastState) {
        DispatchQueue.main.async { [self] in
            let wasHidden = !(panel?.isVisible ?? false)
            viewModel.update(state: state)
            ensurePanel()
            if wasHidden { repositionPanel() }
            panel?.orderFront(nil)
        }
    }

    func updateState(_ state: PodcastState) {
        DispatchQueue.main.async { [self] in
            viewModel.update(state: state)
            if state != .idle {
                ensurePanel()
                panel?.orderFront(nil)
            }
        }
    }

    func updateTitle(_ title: String) {
        DispatchQueue.main.async { [self] in
            viewModel.updateTitle(title)
        }
    }

    func updateTranscript(_ lines: [ScriptLine]) {
        DispatchQueue.main.async { [self] in
            viewModel.updateTranscript(lines)
        }
    }

    func activateLine(_ lineId: UUID, sentence: Int) {
        DispatchQueue.main.async { [self] in
            viewModel.activateLine(lineId, sentence: sentence)
        }
    }

    func updateProgress(message: String, percent: Int) {
        DispatchQueue.main.async { [self] in
            viewModel.updateProgress(message: message, percent: percent)
        }
    }

    func updateChunkProgress(current: Int, total: Int) {
        DispatchQueue.main.async { [self] in
            viewModel.updateChunkProgress(current: current, total: total)
        }
    }

    func updateCacheStatus(canExport: Bool, hasAny: Bool) {
        DispatchQueue.main.async { [self] in
            viewModel.canExportAudio = canExport
            viewModel.hasAnyAudio = hasAny
        }
    }

    func exportMarkdown() {
        DispatchQueue.main.async { [self] in
            var md = "# Podcast: \(viewModel.title)\n\n"
            for line in viewModel.transcript {
                if line.isInterruptMarker {
                    md += "\n---\n*Interrupt: \(line.text)*\n---\n\n"
                } else {
                    md += "**\(line.speaker):** \(line.text)\n\n"
                }
            }

            let savePanel = NSSavePanel()
            savePanel.allowedContentTypes = [.init(filenameExtension: "md")!]
            savePanel.nameFieldStringValue = "\(viewModel.title).md"
            savePanel.level = .floating + 1
            // Center on screen
            if let screen = NSScreen.main {
                let screenFrame = screen.frame
                let panelSize = NSSize(width: 500, height: 300)
                let x = screenFrame.midX - panelSize.width / 2
                let y = screenFrame.midY - panelSize.height / 2
                savePanel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: panelSize), display: true)
            }
            savePanel.begin { response in
                if response == .OK, let url = savePanel.url {
                    try? md.write(to: url, atomically: true, encoding: .utf8)
                }
            }
        }
    }

    func dismiss() {
        DispatchQueue.main.async { [self] in
            viewModel.dismiss()
        }
    }

    func hidePanel() {
        DispatchQueue.main.async { [self] in
            panel?.orderOut(nil)
        }
    }

    func showPanel() {
        DispatchQueue.main.async { [self] in
            panel?.orderFront(nil)
        }
    }

    private func ensurePanel() {
        if panel != nil { return }

        let hostingView = NSHostingView(rootView: PodcastOverlayView(viewModel: viewModel))
        let panel = createGlassPanel(width: 380, height: 260)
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
