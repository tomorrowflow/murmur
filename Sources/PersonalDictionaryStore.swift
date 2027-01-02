import AppKit
import ApplicationServices
import Foundation
import SharedModels

/// The user's dictionary (words and snippets) and the corrections Murmur noticed, saved as JSON
/// in Application Support. Used on the main thread.
final class PersonalDictionaryStore: ObservableObject {
    static let shared = PersonalDictionaryStore()

    struct Suggestion: Codable, Identifiable, Equatable {
        var id = UUID()
        var from: String
        var to: String
        let appName: String?
        /// Where it was learned: "History", a file name, "Claude Code"; nil for a correction seen after pasting.
        var source: String? = nil
        /// What the word is, as the LLM described it.
        var context: String? = nil
        /// The words around where it was said, from Murmur's own dictation.
        var example: String? = nil
    }

    private struct File: Codable {
        var entries: [DictionaryEntry] = []
        var suggestions: [Suggestion] = []
        /// "from→to" pairs the user dismissed, so they aren't offered again.
        var dismissed: [String] = []
        /// The old config.json replacements were imported (nil in files from before).
        var importedReplacements: Bool?
    }

    private static let snapshotLock = NSLock()
    nonisolated(unsafe) private static var _snapshot: [DictionaryEntry] = []
    /// The entries, readable from any thread (transcription runs off the main thread).
    static var snapshot: [DictionaryEntry] {
        snapshotLock.lock(); defer { snapshotLock.unlock() }
        return _snapshot
    }

    /// Opened by "Add to Murmur Dictionary" in the Services menu: the text to fill in as
    /// "Write as". The Dictionary page takes it and clears it.
    @Published var pendingWritten: String?

    @Published var entries: [DictionaryEntry] = [] { didSet { save() } }
    @Published private(set) var suggestions: [Suggestion] = [] { didSet { save() } }
    private var dismissed: Set<String> = []
    private var loading = false

    static let fileURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Murmur/dictionary.json")

    private init() {
        loading = true
        let file = (try? Data(contentsOf: Self.fileURL)).flatMap { try? JSONDecoder().decode(File.self, from: $0) }
        if let file {
            entries = file.entries
            suggestions = file.suggestions
            dismissed = Set(file.dismissed)
        }
        let importNow = file?.importedReplacements != true
        if importNow {
            // Once: the old config.json pairs become Words, skipping any already there.
            let known = Set(entries.map { $0.spoken.lowercased() })
            let imported = PersonalDictionary.entries(fromReplacements: TextReplacements.legacyReplacements())
                .filter { !known.contains($0.spoken.lowercased()) }
            if !imported.isEmpty {
                entries.append(contentsOf: imported)
                print("Dictionary: imported \(imported.count) words from config.json")
            }
        }
        loading = false
        if importNow { save() }
    }

    private func save() {
        Self.snapshotLock.lock()
        Self._snapshot = entries
        Self.snapshotLock.unlock()
        guard !loading else { return }
        let file = File(entries: entries, suggestions: suggestions, dismissed: Array(dismissed).sorted(),
                        importedReplacements: true)
        try? FileManager.default.createDirectory(at: Self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(file).write(to: Self.fileURL, options: .atomic)
    }

    private static func key(_ from: String, _ to: String) -> String { "\(from.lowercased())→\(to)" }

    /// Adds the corrections not already known, offered or dismissed; returns the new ones.
    @discardableResult
    func offer(_ corrections: [CorrectionFinder.Correction], appName: String?, dictated: String? = nil) -> [Suggestion] {
        let known = Set(entries.map { Self.key($0.spoken, $0.written) })
            .union(suggestions.map { Self.key($0.from, $0.to) }).union(dismissed)
        let fresh = corrections.filter { !known.contains(Self.key($0.from, $0.to)) }
            .map { c in
                Suggestion(from: c.from, to: c.to, appName: appName,
                           example: dictated.flatMap { DictationRecords.excerpt(of: c.from, in: $0) })
            }
        if !fresh.isEmpty { suggestions.append(contentsOf: fresh) }
        return fresh
    }

    /// Offers the misheard spellings of learned terms; returns the new suggestions. A term
    /// without misheard spellings teaches nothing to correct and is left out.
    @discardableResult
    func offer(_ terms: [DictionaryCSV.Term], source: String, foundIn records: [DictationRecord] = []) -> [Suggestion] {
        let taken = Set(entries.filter { $0.kind == .word && !$0.spoken.isEmpty }.map { DictionaryCSV.key($0.spoken) })
        let known = Set(entries.map { Self.key($0.spoken, $0.written) })
            .union(suggestions.map { Self.key($0.from, $0.to) }).union(dismissed)
        var fresh: [Suggestion] = []
        for term in terms {
            for variant in term.soundsLike where !taken.contains(DictionaryCSV.key(variant))
                && DictionaryCSV.key(variant) != DictionaryCSV.key(term.term)
                && !known.contains(Self.key(variant, term.term))
                && !fresh.contains(where: { DictionaryCSV.key($0.from) == DictionaryCSV.key(variant) }) {
                fresh.append(Suggestion(from: variant, to: term.term, appName: nil, source: source,
                                        context: term.context.isEmpty ? nil : term.context,
                                        example: DictationRecords.example(of: variant, in: records)))
            }
        }
        if !fresh.isEmpty { suggestions.append(contentsOf: fresh) }
        return fresh
    }

    func accept(_ s: Suggestion) {
        acceptAll([s])
    }

    /// Adds the suggestions as Words, merged into words already there (as an import does).
    func acceptAll(_ list: [Suggestion]) {
        let ids = Set(list.map(\.id))
        let terms = list.map { DictionaryCSV.Term(term: $0.to, soundsLike: [$0.from], context: $0.context ?? "") }
        let merged = DictionaryCSV.merge(terms, into: entries).entries
        suggestions.removeAll { ids.contains($0.id) }
        entries = merged
    }

    /// Finds an example for suggestions that have none, such as those learned before examples were kept.
    func fillMissingExamples(from records: [DictationRecord]) {
        guard suggestions.contains(where: { $0.example == nil }), !records.isEmpty else { return }
        var changed = false
        var filled = suggestions
        for i in filled.indices where filled[i].example == nil {
            if let example = DictationRecords.example(of: filled[i].from, in: records) {
                filled[i].example = example
                changed = true
            }
        }
        if changed { suggestions = filled }
    }

    /// Adds a suggestion the user corrected first.
    func acceptEdited(_ s: Suggestion) {
        guard let index = suggestions.firstIndex(where: { $0.id == s.id }) else { return }
        suggestions[index] = s
        acceptAll([s])
    }

    func dismiss(_ s: Suggestion) {
        dismissAll([s])
    }

    func dismissAll(_ list: [Suggestion]) {
        let ids = Set(list.map(\.id))
        suggestions.removeAll { ids.contains($0.id) }
        dismissed.formUnion(list.map { Self.key($0.from, $0.to) })
        save()
    }

    /// Replaces the Words with `words` and keeps a copy of the file as it was.
    func replaceWords(with words: [DictionaryEntry]) {
        let backup = Self.fileURL.deletingLastPathComponent()
            .appendingPathComponent("dictionary-backup-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.copyItem(at: Self.fileURL, to: backup)
        entries = entries.filter { $0.kind != .word } + words
    }
}

/// After a dictation is pasted, looks at the text field again a little later and turns the
/// words the user corrected into dictionary suggestions. Only reads the field Murmur pasted into,
/// never password fields. It keeps the corrected word pairs and a few words of Murmur's own
/// dictation around each one, nothing of the field.
enum CorrectionWatcher {
    static let enabledKey = "dictionary.learnFromCorrections"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    static func watch(pasted: String, in app: NSRunningApplication?) {
        guard isEnabled, let app, app.bundleIdentifier != Bundle.main.bundleIdentifier,
              pasted.split(separator: " ").count >= 2 else { return }
        let pid = app.processIdentifier, name = app.localizedName
        for delay in [8.0, 30.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard let field = focusedText(pid: pid) else { return }
                let corrections = CorrectionFinder.corrections(pasted: pasted, field: field)
                let fresh = PersonalDictionaryStore.shared.offer(corrections, appName: name, dictated: pasted)
                guard let first = fresh.first else { return }
                let more = fresh.count > 1 ? " and \(fresh.count - 1) more" : ""
                AppNotifier.notify(
                    title: "Add \u{201C}\(first.to)\u{201D} to your dictionary?",
                    body: "You changed \u{201C}\(first.from)\u{201D} to \u{201C}\(first.to)\u{201D}\(more). Review in Murmur Settings → Dictionary."
                )
            }
        }
    }

    /// The text of the app's focused field, unless it's a password field or huge.
    private static func focusedText(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        let field = element as! AXUIElement
        var subrole: CFTypeRef?
        if AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole) == .success,
           (subrole as? String) == (kAXSecureTextFieldSubrole as String) { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, kAXValueAttribute as CFString, &value) == .success,
              let text = value as? String, text.count < 200_000 else { return nil }
        return text
    }
}
