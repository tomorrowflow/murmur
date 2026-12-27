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
        let from: String
        let to: String
        let appName: String?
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
    func offer(_ corrections: [CorrectionFinder.Correction], appName: String?) -> [Suggestion] {
        let known = Set(entries.map { Self.key($0.spoken, $0.written) })
            .union(suggestions.map { Self.key($0.from, $0.to) }).union(dismissed)
        let fresh = corrections.filter { !known.contains(Self.key($0.from, $0.to)) }
            .map { Suggestion(from: $0.from, to: $0.to, appName: appName) }
        if !fresh.isEmpty { suggestions.append(contentsOf: fresh) }
        return fresh
    }

    func accept(_ s: Suggestion) {
        suggestions.removeAll { $0.id == s.id }
        entries.append(DictionaryEntry(kind: .word, spoken: s.from, written: s.to))
    }

    func dismiss(_ s: Suggestion) {
        suggestions.removeAll { $0.id == s.id }
        dismissed.insert(Self.key(s.from, s.to))
        save()
    }
}

/// After a dictation is pasted, looks at the text field again a little later and turns the
/// words the user corrected into dictionary suggestions. Only reads the field Murmur pasted into,
/// never password fields, and keeps nothing but the corrected word pairs.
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
                let fresh = PersonalDictionaryStore.shared.offer(corrections, appName: name)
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
