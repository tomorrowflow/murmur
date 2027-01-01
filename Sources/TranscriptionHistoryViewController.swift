import Cocoa
import SharedModels
import UniformTypeIdentifiers

private struct ParsedEntry {
    let question: String?
    let answer: String

    init(text: String) {
        // Parse "Q: ...\nA: ..." format from OpenClaw entries
        if text.hasPrefix("Q: "), let aRange = text.range(of: "\nA: ") {
            question = String(text[text.index(text.startIndex, offsetBy: 3)..<aRange.lowerBound])
            answer = String(text[aRange.upperBound...])
        } else {
            question = nil
            answer = text
        }
    }
}

/// Maximum number of preview lines shown before a "show more" ellipsis.
private let kPreviewLineLimit = 2

/// Return copies the selected entry and closes the window, like double-click.
private final class HistoryTableView: NSTableView {
    var onReturn: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, selectedRow >= 0 { onReturn?() } else { super.keyDown(with: event) }
    }
}

class TranscriptionHistoryViewController: NSViewController, NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate, NSMenuDelegate {
    private let tableView: HistoryTableView
    private let scrollView: NSScrollView
    private let clearButton: NSButton
    private let refreshButton: NSButton
    private let exportButton = NSButton(title: "Export for Dictionary…", target: nil, action: nil)
    private let titleLabel: NSTextField
    private let filterControl: NSSegmentedControl
    private let searchField: NSSearchField
    private var allEntries: [TranscriptionEntry] = []
    private var allParsed: [ParsedEntry] = []
    private var entries: [TranscriptionEntry] = []
    private var parsed: [ParsedEntry] = []
    private var copiedRow: Int? = nil
    private var copiedResetTimer: Timer?
    private var activeFilter: HistoryEntryKind? = nil
    private var searchQuery: String = ""
    /// Closes the window and gives focus back to the app that was in front.
    var onDismiss: (() -> Void)?

    init() {
        self.tableView = HistoryTableView()
        self.scrollView = NSScrollView()
        self.clearButton = NSButton(title: "Clear History", target: nil, action: #selector(clearHistory))
        self.refreshButton = NSButton(title: "Refresh", target: nil, action: #selector(refreshHistory))
        self.titleLabel = NSTextField(labelWithString: "History")
        self.filterControl = NSSegmentedControl(labels: ["All", "Transcripts", "Recaps", "Podcasts", "Approvals"], trackingMode: .selectOne, target: nil, action: #selector(filterChanged))
        self.searchField = NSSearchField()

        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        self.view = NSView(frame: NSRect(x: 0, y: 0, width: 720, height: 560))
        setupUI()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        loadEntries()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        loadEntries()
    }

    private func setupUI() {
        titleLabel.font = .boldSystemFont(ofSize: 14)
        titleLabel.alignment = .left
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)

        filterControl.target = self
        filterControl.action = #selector(filterChanged)
        filterControl.selectedSegment = 0
        filterControl.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(filterControl)

        searchField.placeholderString = "Search text…"
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = false
        searchField.sendsWholeSearchString = false
        searchField.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(searchField)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = false
        scrollView.borderType = .lineBorder
        view.addSubview(scrollView)

        tableView.delegate = self
        tableView.dataSource = self
        tableView.headerView = nil
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.selectionHighlightStyle = .regular
        tableView.allowsMultipleSelection = false
        tableView.target = self
        tableView.action = nil
        tableView.doubleAction = #selector(tableDoubleClicked)
        tableView.onReturn = { [weak self] in
            guard let self else { return }
            self.copyAndClose(self.tableView.selectedRow)
        }

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
        column.title = ""
        tableView.addTableColumn(column)

        scrollView.documentView = tableView

        let menu = NSMenu()
        menu.delegate = self   // items depend on the clicked row; built in menuNeedsUpdate
        tableView.menu = menu

        clearButton.target = self
        clearButton.bezelStyle = .rounded
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(clearButton)

        refreshButton.target = self
        refreshButton.bezelStyle = .rounded
        refreshButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(refreshButton)

        exportButton.target = self
        exportButton.action = #selector(exportForDictionary)
        exportButton.bezelStyle = .rounded
        exportButton.toolTip = "Save your dictations as a .jsonl file to learn dictionary words from, in Settings → Dictionary on any Mac or with Claude (docs/DICTIONARY-FROM-CHATS.md)"
        exportButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(exportButton)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            filterControl.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            filterControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),

            searchField.centerYAnchor.constraint(equalTo: filterControl.centerYAnchor),
            searchField.leadingAnchor.constraint(equalTo: filterControl.trailingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            scrollView.topAnchor.constraint(equalTo: filterControl.bottomAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            scrollView.bottomAnchor.constraint(equalTo: clearButton.topAnchor, constant: -20),

            clearButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
            clearButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            clearButton.widthAnchor.constraint(equalToConstant: 120),

            refreshButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
            refreshButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            refreshButton.widthAnchor.constraint(equalToConstant: 100),

            exportButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
            exportButton.leadingAnchor.constraint(equalTo: clearButton.trailingAnchor, constant: 12)
        ])
    }

    private func loadEntries() {
        allEntries = TranscriptionHistory.shared.getEntries()
        allParsed = allEntries.map { ParsedEntry(text: $0.text) }
        applyFilter()

        if allEntries.isEmpty {
            titleLabel.stringValue = "No history yet"
            clearButton.isEnabled = false
        } else {
            // One pass instead of three full scans of the history.
            var countsByKind: [HistoryEntryKind: Int] = [:]
            for entry in allEntries { countsByKind[entry.kind, default: 0] += 1 }
            let podcastCount = countsByKind[.podcast] ?? 0
            let recapCount = countsByKind[.recap] ?? 0
            let permissionCount = countsByKind[.permission] ?? 0
            let transcriptCount = allEntries.count - podcastCount - recapCount - permissionCount
            var parts: [String] = []
            parts.append("\(transcriptCount) transcript\(transcriptCount == 1 ? "" : "s")")
            parts.append("\(recapCount) recap\(recapCount == 1 ? "" : "s")")
            parts.append("\(podcastCount) podcast\(podcastCount == 1 ? "" : "s")")
            if permissionCount > 0 {
                parts.append("\(permissionCount) approval\(permissionCount == 1 ? "" : "s")")
            }
            titleLabel.stringValue = "History — " + parts.joined(separator: ", ")
            clearButton.isEnabled = true
        }
    }

    private func applyFilter() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var filtered: [(TranscriptionEntry, ParsedEntry)] = []
        for (entry, p) in zip(allEntries, allParsed) {
            if let kind = activeFilter, entry.kind != kind { continue }
            if !query.isEmpty {
                let haystack = [entry.text, entry.title ?? "", entry.spokenText ?? "", entry.rawText ?? "",
                                entry.sourceAppName ?? "", entry.modeName ?? ""]
                    .joined(separator: " ")
                    .lowercased()
                if !haystack.contains(query) { continue }
            }
            filtered.append((entry, p))
        }
        entries = filtered.map { $0.0 }
        parsed = filtered.map { $0.1 }
        tableView.reloadData()
    }

    @objc private func filterChanged() {
        switch filterControl.selectedSegment {
        case 1: activeFilter = .transcript
        case 2: activeFilter = .recap
        case 3: activeFilter = .podcast
        case 4: activeFilter = .permission
        default: activeFilter = nil
        }
        applyFilter()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        searchQuery = field.stringValue
        applyFilter()
    }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "Clear History"
        alert.informativeText = "Are you sure you want to clear all history? This also removes saved podcast audio files."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")

        if alert.runModal() == .alertFirstButtonReturn {
            TranscriptionHistory.shared.clearHistory()
            loadEntries()
        }
    }

    /// The dictations in the format of scripts/collect-dictations.py, for another Murmur or for Claude.
    @objc private func exportForDictionary() {
        let records = DictionaryLearner.historyRecords()
        guard !records.isEmpty else { return }
        let panel = NSSavePanel()
        let host = Host.current().localizedName?.replacingOccurrences(of: " ", with: "-").lowercased() ?? "mac"
        let day = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        panel.nameFieldStringValue = "murmur-dictations-\(host)-\(day).jsonl"
        guard let window = view.window else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try DictationRecords.jsonl(records).write(to: url, options: .atomic)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    @objc func refreshHistory() {
        loadEntries()
    }

    /// Selects the newest entry and focuses the list, so Return copies it right away.
    func focusLatest() {
        guard !entries.isEmpty else { return }
        tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        tableView.scrollRowToVisible(0)
        view.window?.makeFirstResponder(tableView)
    }

    override func cancelOperation(_ sender: Any?) {
        onDismiss?()
    }

    // MARK: - Copy / Save / Delete actions

    private func previewText(at row: Int) -> String {
        guard row >= 0, row < parsed.count else { return "" }
        let entry = entries[row]
        if entry.kind == .podcast {
            // Strip markdown markers for a cleaner preview while keeping the
            // full markdown in the clipboard copy.
            return cleanedPodcastPreview(text: entry.text)
        }
        return parsed[row].answer
    }

    private func cleanedPodcastPreview(text: String) -> String {
        // Drop the title header, unwrap **speaker:** bold, drop horizontal rules.
        var lines: [String] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            if line.hasPrefix("# ") { continue }
            if line == "---" { continue }
            if line.hasPrefix("**") {
                line = line.replacingOccurrences(of: "**", with: "")
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { lines.append(trimmed) }
        }
        return lines.joined(separator: "\n")
    }

    @discardableResult
    private func copyToPasteboard(_ row: Int) -> Bool {
        guard row >= 0, row < entries.count else { return false }
        let entry = entries[row]
        let text = entry.kind == .podcast ? entry.text : parsed[row].answer
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        return true
    }

    private func copyAndClose(_ row: Int) {
        guard copyToPasteboard(row) else { return }
        onDismiss?()
    }

    @objc private func tableDoubleClicked() {
        copyAndClose(tableView.clickedRow)
    }

    private func copyTextForRow(_ row: Int) {
        guard copyToPasteboard(row) else { return }

        copiedResetTimer?.invalidate()
        copiedRow = row
        tableView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))

        copiedResetTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            let previousRow = self.copiedRow
            self.copiedRow = nil
            if let previousRow = previousRow, previousRow < self.entries.count {
                self.tableView.reloadData(forRowIndexes: IndexSet(integer: previousRow), columnIndexes: IndexSet(integer: 0))
            }
        }
    }

    private func saveAudioForRow(_ row: Int) {
        guard row >= 0, row < entries.count else { return }
        let entry = entries[row]
        guard entry.kind == .podcast,
              let sourceURL = TranscriptionHistory.shared.audioURL(for: entry) else {
            NSSound.beep()
            return
        }

        let savePanel = NSSavePanel()
        savePanel.title = "Save Podcast Audio"
        if #available(macOS 11.0, *) {
            savePanel.allowedContentTypes = [UTType.wav]
        } else {
            savePanel.allowedFileTypes = ["wav"]
        }
        let safeTitle = (entry.title ?? "Podcast")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        savePanel.nameFieldStringValue = "\(safeTitle).wav"

        savePanel.begin { response in
            guard response == .OK, let destURL = savePanel.url else { return }
            do {
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try FileManager.default.removeItem(at: destURL)
                }
                try FileManager.default.copyItem(at: sourceURL, to: destURL)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private func deleteRow(_ row: Int) {
        guard row >= 0, row < entries.count else { return }
        let targetID = entries[row].id
        if let storageIndex = allEntries.firstIndex(where: { $0.id == targetID }) {
            TranscriptionHistory.shared.deleteEntry(at: storageIndex)
        }
        loadEntries()
    }

    @objc private func copyButtonClicked(_ sender: NSButton) {
        copyTextForRow(sender.tag)
    }

    @objc private func copyAndCloseButtonClicked(_ sender: NSButton) {
        copyAndClose(sender.tag)
    }

    @objc private func saveAudioButtonClicked(_ sender: NSButton) {
        saveAudioForRow(sender.tag)
    }

    @objc private func copySpokenButtonClicked(_ sender: NSButton) {
        copySpokenForRow(sender.tag)
    }

    private func copySpokenForRow(_ row: Int) {
        guard row >= 0, row < entries.count,
              let spoken = entries[row].spokenText else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(spoken, forType: .string)
    }

    // MARK: - Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(NSMenuItem(title: "Copy Text", action: #selector(contextCopy), keyEquivalent: "c"))
        menu.addItem(NSMenuItem(title: "Copy and Close", action: #selector(contextCopyAndClose), keyEquivalent: ""))
        let row = tableView.clickedRow
        if row >= 0, row < entries.count, entries[row].kind == .transcript, entries[row].durationSeconds != nil {
            let entry = entries[row]
            if entry.rawText != nil {
                menu.addItem(NSMenuItem(title: "Copy Original Transcript", action: #selector(contextCopyRaw), keyEquivalent: ""))
            }
            let again = NSMenuItem(title: "Clean Up Again", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let plain = NSMenuItem(title: "Default Cleanup", action: #selector(contextCleanUpAgain(_:)), keyEquivalent: "")
            plain.representedObject = row
            sub.addItem(plain)
            let modes = DictationModeStore.shared.modes
            if !modes.isEmpty { sub.addItem(.separator()) }
            for mode in modes {
                let item = NSMenuItem(title: mode.name, action: #selector(contextCleanUpAgain(_:)), keyEquivalent: "")
                item.representedObject = CleanUpRequest(row: row, modeID: mode.id)
                sub.addItem(item)
            }
            again.submenu = sub
            menu.addItem(again)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Save Audio…", action: #selector(contextSaveAudio), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Delete", action: #selector(contextDelete), keyEquivalent: ""))
    }

    private final class CleanUpRequest: NSObject {
        let row: Int, modeID: UUID
        init(row: Int, modeID: UUID) { self.row = row; self.modeID = modeID }
    }

    @objc private func contextCopyRaw() {
        let row = tableView.clickedRow
        guard row >= 0, row < entries.count, let raw = entries[row].rawText else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(raw, forType: .string)
    }

    /// Runs the original transcript through the cleanup again (optionally as a mode) and copies the result.
    @objc private func contextCleanUpAgain(_ sender: NSMenuItem) {
        let request = sender.representedObject as? CleanUpRequest
        let row = request?.row ?? (sender.representedObject as? Int ?? -1)
        guard row >= 0, row < entries.count else { return }
        let entry = entries[row]
        let store = DictationModeStore.shared
        let mode = request.flatMap { r in store.modes.first { $0.id == r.modeID } }
        let source = PersonalDictionary.applyWords(AppDelegate.withoutFillersAndTakeBacks(entry.rawText ?? entry.text), entries: PersonalDictionaryStore.shared.entries)
        let dictionary = PersonalDictionaryStore.shared.entries
        let system = DictationPrompt.system(mode: mode, userInstructions: store.userInstructions, aboutMe: store.aboutMe,
                                            vocabulary: PersonalDictionary.vocabulary(dictionary))
        Task { @MainActor in
            do {
                let output = try await LLMClient().chat(system: system, user: DictationPrompt.user(transcript: source))
                let result = PersonalDictionary.applySnippets(output.trimmingCharacters(in: .whitespacesAndNewlines), entries: dictionary)
                guard !result.isEmpty else { throw CocoaError(.featureUnsupported) }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(result, forType: .string)
                AppNotifier.notify(title: "Cleaned up again\(mode.map { " (\($0.name))" } ?? "") — copied", body: result)
            } catch {
                AppNotifier.notify(title: "Couldn't clean up again", body: "The LLM didn't answer: \(error.localizedDescription). Check the LLM in Settings → Accounts.")
            }
        }
    }

    @objc private func contextCopy() {
        copyTextForRow(tableView.clickedRow)
    }

    @objc private func contextCopyAndClose() {
        copyAndClose(tableView.clickedRow)
    }

    @objc private func contextSaveAudio() {
        saveAudioForRow(tableView.clickedRow)
    }

    @objc private func contextDelete() {
        deleteRow(tableView.clickedRow)
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        return entries.count
    }

    // MARK: - NSTableViewDelegate

    private let kRowLeadingInset: CGFloat = 12
    private let kRowTrailingInset: CGFloat = 10
    private let kRowTopInset: CGFloat = 6
    private let kRowBottomInset: CGFloat = 6
    private let kButtonColumnWidth: CGFloat = 290
    private let kTimeColumnWidth: CGFloat = 108

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < entries.count else { return nil }
        let entry = entries[row]
        let p = parsed[row]
        let isCopied = copiedRow == row
        let isPodcast = entry.kind == .podcast
        let isRecap = entry.kind == .recap

        let cellView = NSView()

        // --- Header row: time + kind badge + (optional) podcast title ---
        let timeLabel = NSTextField(labelWithString: formatDate(entry.timestamp))
        timeLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = .secondaryLabelColor
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        cellView.addSubview(timeLabel)

        let badgeText: String
        let badgeColor: NSColor
        if isPodcast {
            badgeText = "Podcast"
            badgeColor = .systemPurple
        } else if isRecap {
            badgeText = "Claude Recap"
            badgeColor = .systemOrange
        } else if entry.kind == .permission {
            badgeText = "Tool Approval — \(entry.title ?? "?")"
            badgeColor = .systemYellow
        } else {
            badgeText = (["Transcript"] + dictationDetails(entry)).joined(separator: " · ")
            badgeColor = .systemTeal
        }
        let badge = NSTextField(labelWithString: badgeText)
        badge.font = .systemFont(ofSize: 10, weight: .semibold)
        badge.textColor = badgeColor
        badge.lineBreakMode = .byTruncatingTail
        badge.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.translatesAutoresizingMaskIntoConstraints = false
        cellView.addSubview(badge)

        // --- Action buttons (right side) ---
        func button(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.tag = row
            return b
        }
        var buttons = [button(isCopied ? "Copied!" : "Copy", #selector(copyButtonClicked(_:))),
                       button("Copy & Close", #selector(copyAndCloseButtonClicked(_:)))]
        buttons[0].widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
        if isPodcast {
            let audio = button("Save Audio", #selector(saveAudioButtonClicked(_:)))
            audio.isEnabled = TranscriptionHistory.shared.audioURL(for: entry) != nil
            buttons.append(audio)
        } else if isRecap, entry.spokenText != nil {
            buttons.append(button("Copy Spoken", #selector(copySpokenButtonClicked(_:))))
        }
        let buttonStack = NSStackView(views: buttons)
        buttonStack.orientation = .horizontal
        buttonStack.spacing = 6
        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        cellView.addSubview(buttonStack)
        NSLayoutConstraint.activate([
            buttonStack.topAnchor.constraint(equalTo: cellView.topAnchor, constant: kRowTopInset),
            buttonStack.trailingAnchor.constraint(equalTo: cellView.trailingAnchor, constant: -kRowTrailingInset),
            badge.trailingAnchor.constraint(lessThanOrEqualTo: buttonStack.leadingAnchor, constant: -8),
        ])
        let trailingAnchorForPreview = buttonStack.leadingAnchor

        NSLayoutConstraint.activate([
            timeLabel.leadingAnchor.constraint(equalTo: cellView.leadingAnchor, constant: kRowLeadingInset),
            timeLabel.topAnchor.constraint(equalTo: cellView.topAnchor, constant: kRowTopInset),
            timeLabel.widthAnchor.constraint(lessThanOrEqualToConstant: kTimeColumnWidth),

            badge.leadingAnchor.constraint(equalTo: timeLabel.trailingAnchor, constant: 8),
            badge.centerYAnchor.constraint(equalTo: timeLabel.centerYAnchor),
        ])

        // --- Body: optional title, optional question, then preview text ---
        var previousBottom = timeLabel.bottomAnchor
        let bodyLeading = cellView.leadingAnchor
        let bodyTrailing = trailingAnchorForPreview

        if isPodcast, let title = entry.title, !title.isEmpty {
            let titleLabel = NSTextField(labelWithString: title)
            titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
            titleLabel.textColor = .labelColor
            titleLabel.maximumNumberOfLines = 1
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            cellView.addSubview(titleLabel)

            NSLayoutConstraint.activate([
                titleLabel.leadingAnchor.constraint(equalTo: bodyLeading, constant: kRowLeadingInset),
                titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: bodyTrailing, constant: -8),
                titleLabel.topAnchor.constraint(equalTo: previousBottom, constant: 6),
            ])
            previousBottom = titleLabel.bottomAnchor
        }

        if !isPodcast, let question = p.question {
            let questionLabel = NSTextField(wrappingLabelWithString: question)
            questionLabel.font = .systemFont(ofSize: 12)
            questionLabel.textColor = .secondaryLabelColor
            questionLabel.maximumNumberOfLines = 2
            questionLabel.lineBreakMode = .byTruncatingTail
            questionLabel.translatesAutoresizingMaskIntoConstraints = false
            cellView.addSubview(questionLabel)

            NSLayoutConstraint.activate([
                questionLabel.leadingAnchor.constraint(equalTo: bodyLeading, constant: kRowLeadingInset),
                questionLabel.trailingAnchor.constraint(lessThanOrEqualTo: bodyTrailing, constant: -8),
                questionLabel.topAnchor.constraint(equalTo: previousBottom, constant: 4),
            ])
            previousBottom = questionLabel.bottomAnchor
        }

        let preview = previewText(at: row)
        let previewLabel = NSTextField(wrappingLabelWithString: preview)
        previewLabel.font = .systemFont(ofSize: 14)
        previewLabel.textColor = .labelColor
        previewLabel.maximumNumberOfLines = kPreviewLineLimit
        previewLabel.lineBreakMode = .byTruncatingTail
        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        cellView.addSubview(previewLabel)

        NSLayoutConstraint.activate([
            previewLabel.leadingAnchor.constraint(equalTo: bodyLeading, constant: kRowLeadingInset),
            previewLabel.trailingAnchor.constraint(lessThanOrEqualTo: bodyTrailing, constant: -8),
            previewLabel.topAnchor.constraint(equalTo: previousBottom, constant: 4),
            previewLabel.bottomAnchor.constraint(lessThanOrEqualTo: cellView.bottomAnchor, constant: -kRowBottomInset),
        ])

        return cellView
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard row < entries.count else { return 48 }
        let entry = entries[row]
        let p = parsed[row]
        let isPodcast = entry.kind == .podcast
        let availableWidth = max(tableView.bounds.width - kRowLeadingInset - kButtonColumnWidth - kRowTrailingInset, 200)

        var total: CGFloat = kRowTopInset + kRowBottomInset
        // First row: time + badge (≈ 16pt tall) + 4pt spacer
        total += 16 + 4

        if isPodcast, let title = entry.title, !title.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]
            let size = (title as NSString).boundingRect(
                with: NSSize(width: availableWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs
            )
            total += min(size.height, 22) + 4
        }

        if !isPodcast, let question = p.question {
            let qAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12)]
            let qSize = (question as NSString).boundingRect(
                with: NSSize(width: availableWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: qAttrs
            )
            total += min(qSize.height, 32) + 4 // cap at 2 lines
        }

        // Preview: always reserve 2 lines of space so short and long entries
        // render at a consistent height (longer ones tail-truncate). The height
        // is fixed, so the preview text itself isn't needed here — building it
        // rewrote the whole podcast markdown once per row per reload.
        let lineHeight: CGFloat = 18
        let previewHeight = lineHeight * CGFloat(kPreviewLineLimit) + 2
        total += previewHeight

        return total
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "h:mm a"; return f
    }()
    private static let dayTimeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "MMM d, h:mm a"; return f
    }()

    private func formatDate(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return Self.timeFormatter.string(from: date) }
        if calendar.isDateInYesterday(date) { return "Yesterday " + Self.timeFormatter.string(from: date) }
        return Self.dayTimeFormatter.string(from: date)
    }

    /// Where a dictation went, which mode shaped it, and how long it was.
    private func dictationDetails(_ entry: TranscriptionEntry) -> [String] {
        var parts: [String] = []
        if let app = entry.sourceAppName { parts.append(app) }
        if let mode = entry.modeName { parts.append(mode) }
        if let seconds = entry.durationSeconds {
            let s = Int(seconds.rounded())
            parts.append(s < 60 ? "\(s)s" : "\(s / 60):\(String(format: "%02d", s % 60))")
        }
        return parts
    }
}
