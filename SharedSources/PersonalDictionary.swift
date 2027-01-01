import Foundation

/// One entry in the user's dictionary.
public struct DictionaryEntry: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case word, snippet }

    public var id: UUID
    public var kind: Kind
    /// What Murmur hears: the misheard spelling for a word, or the spoken cue for a snippet.
    public var spoken: String
    /// What gets pasted instead.
    public var written: String
    /// What the word is (a company, a colleague), kept for the CSV shared with whishper-reloaded.
    public var context: String?

    public init(id: UUID = UUID(), kind: Kind, spoken: String, written: String, context: String? = nil) {
        self.id = id
        self.kind = kind
        self.spoken = spoken
        self.written = written
        self.context = context
    }
}

public enum PersonalDictionary {
    /// Words: each spoken form, as a whole word or phrase and in any case, becomes its written form.
    public static func applyWords(_ text: String, entries: [DictionaryEntry]) -> String {
        entries.filter { $0.kind == .word && !$0.spoken.isEmpty }
            .sorted { $0.spoken.count > $1.spoken.count }   // longer phrases first
            .reduce(text) { result, entry in replaceWholeWords(entry.spoken, with: entry.written, in: result) }
    }

    /// Snippets: a dictation that is only the cue becomes the snippet text; a cue inside a
    /// longer dictation is replaced in place.
    public static func applySnippets(_ text: String, entries: [DictionaryEntry]) -> String {
        let snippets = entries.filter { $0.kind == .snippet && !$0.spoken.isEmpty }
        let bare = normalized(text)
        if let whole = snippets.first(where: { normalized($0.spoken) == bare }) { return whole.written }
        return snippets.sorted { $0.spoken.count > $1.spoken.count }
            .reduce(text) { result, entry in replaceWholeWords(entry.spoken, with: entry.written, in: result) }
    }

    /// Word entries for the find-and-replace pairs of the old `config.json`. Pairs that differ
    /// only in capitals become one entry (matching ignores case), preferring the written form
    /// with capitals; a sentence-ending mark both sides share is dropped, since entries match
    /// whole words and the mark stays in the text.
    public static func entries(fromReplacements replacements: [String: String]) -> [DictionaryEntry] {
        var chosen: [String: (spoken: String, written: String)] = [:]
        for (find, replace) in replacements.sorted(by: { $0.key < $1.key }) {
            var spoken = find.trimmingCharacters(in: .whitespaces)
            var written = replace.trimmingCharacters(in: .whitespaces)
            while let last = spoken.last, ".!?,".contains(last), written.last == last {
                spoken.removeLast(); written.removeLast()
            }
            guard !spoken.isEmpty, !written.isEmpty, normalized(spoken) != normalized(written) || spoken != written else { continue }
            let key = normalized(spoken)
            if let existing = chosen[key], preferred(existing.written, over: written) { continue }
            chosen[key] = (spoken, written)
        }
        return chosen.keys.sorted().map { DictionaryEntry(kind: .word, spoken: chosen[$0]!.spoken, written: chosen[$0]!.written) }
    }

    /// Between two spellings of one entry: real capitals ("Claude Code") beat lowercase, but
    /// a capital that only starts a sentence ("Let's make…") loses to the plain form.
    private static func preferred(_ a: String, over b: String) -> Bool {
        func sentenceCase(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst().lowercased() }
        let aCaps = a != a.lowercased(), bCaps = b != b.lowercased()
        if aCaps == bCaps { return true }
        let capped = aCaps ? a : b
        let onlyStartsSentence = capped == sentenceCase(capped) && capped.dropFirst() == capped.lowercased().dropFirst()
        return onlyStartsSentence ? !aCaps : aCaps
    }

    /// The words for Parakeet to listen for: each written form with the misheard forms that map to it.
    public static func boostTerms(_ entries: [DictionaryEntry]) -> [VocabularyBooster.Term] {
        let words = entries.filter { $0.kind == .word && !$0.written.isEmpty }
        let grouped = Dictionary(grouping: words, by: \.written)
        return grouped.keys.sorted().map { written in
            VocabularyBooster.Term(written: written, misheard: grouped[written]!.map(\.spoken).filter { !$0.isEmpty })
        }
    }

    /// Spellings the cleanup model should keep exactly.
    public static func vocabulary(_ entries: [DictionaryEntry]) -> [String] {
        Array(Set(entries.filter { $0.kind == .word }.map(\.written))).sorted()
    }

    static func normalized(_ s: String) -> String {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func replaceWholeWords(_ phrase: String, with replacement: String, in text: String) -> String {
        // Words in the phrase may be separated by spaces, hyphens, dots, underscores or apostrophes,
        // however the speech model wrote them: "cloud.md", "cloud md", "let's".
        let words = phrase.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !words.isEmpty,
              let regex = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])" + words.joined(separator: "[\\s\\-._'’]+") + "(?![\\p{L}\\p{N}])",
                                                   options: [.caseInsensitive]) else { return text }
        let template = NSRegularExpression.escapedTemplate(for: replacement)
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}

/// Finds the words a user corrected after Murmur pasted: compares the pasted text with the
/// field's contents a little later.
public enum CorrectionFinder {
    public struct Correction: Equatable, Sendable {
        public let from: String
        public let to: String
        public init(from: String, to: String) { self.from = from; self.to = to }
    }

    private struct Token { let text: String; let key: String }

    private static func tokens(_ s: String) -> [Token] {
        s.split(whereSeparator: { $0.isWhitespace }).compactMap { raw in
            let word = raw.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            return word.isEmpty ? nil : Token(text: word, key: word.lowercased())
        }
    }

    /// Corrections of one to three words. Empty when the pasted text can't be found in the field
    /// (rewritten, deleted, or the field is something else).
    public static func corrections(pasted: String, field: String) -> [Correction] {
        let p = tokens(pasted)
        var f = tokens(field)
        guard p.count >= 2, !f.isEmpty else { return [] }
        if f.count > 4000 { f = Array(f.suffix(4000)) }

        // Edit distance of the pasted words against the best-matching stretch of the field
        // (free gaps before and after it in the field).
        let n = p.count, m = f.count
        var cost = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in 1...n { cost[i][0] = i }
        for i in 1...n {
            for j in 1...m {
                let sub = cost[i - 1][j - 1] + (p[i - 1].key == f[j - 1].key ? 0 : 1)
                cost[i][j] = min(sub, cost[i - 1][j] + 1, cost[i][j - 1] + 1)
            }
        }
        guard let endJ = (0...m).min(by: { cost[n][$0] < cost[n][$1] }) else { return [] }

        // Walk back, collecting aligned pairs.
        enum Step { case same(Int, Int), changed(Int?, Int?) }
        var steps: [Step] = []
        var i = n, j = endJ
        while i > 0 {
            if j > 0, cost[i][j] == cost[i - 1][j - 1] + (p[i - 1].key == f[j - 1].key ? 0 : 1) {
                steps.append(p[i - 1].key == f[j - 1].key ? .same(i - 1, j - 1) : .changed(i - 1, j - 1))
                i -= 1; j -= 1
            } else if cost[i][j] == cost[i - 1][j] + 1 {
                steps.append(.changed(i - 1, nil)); i -= 1
            } else {
                steps.append(.changed(nil, j - 1)); j -= 1
            }
        }
        steps.reverse()

        let matched = steps.filter { if case .same = $0 { return true }; return false }.count
        guard Double(matched) / Double(n) >= 0.6 else { return [] }

        var found: [Correction] = []
        var fromWords: [String] = [], toWords: [String] = []
        var onlyCapitals = true   // the block so far differs only in capitals
        func flush() {
            defer { fromWords = []; toWords = []; onlyCapitals = true }
            guard (1...3).contains(fromWords.count), (1...3).contains(toWords.count) else { return }
            let from = fromWords.joined(separator: " "), to = toWords.joined(separator: " ")
            let keep = onlyCapitals ? meaningfulCaseChange(from, to) : looksLikeCorrection(from, to)
            if keep { found.append(Correction(from: from, to: to)) }
        }
        for step in steps {
            switch step {
            case .changed(let pi, let fj):
                onlyCapitals = false
                if let pi { fromWords.append(p[pi].text) }
                if let fj { toWords.append(f[fj].text) }
            case .same(let pi, let fj):
                let a = p[pi].text, b = f[fj].text
                if a == b { flush(); continue }
                // Same word in other capitals: part of a neighbouring correction ("cloud code" →
                // "Claude Code"), or a correction of its own when it means something (github → GitHub).
                if !onlyCapitals || fromWords.isEmpty {
                    fromWords.append(a); toWords.append(b)
                } else {
                    flush(); fromWords.append(a); toWords.append(b)
                }
            }
        }
        flush()
        return found.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// A respelling, not a different word: similar letters, not just a short function word.
    static func looksLikeCorrection(_ from: String, _ to: String) -> Bool {
        let a = from.lowercased(), b = to.lowercased()
        guard a != b, max(a.count, b.count) >= 3, b.contains(where: \.isLetter) else { return false }
        return Double(levenshtein(Array(a), Array(b))) / Double(max(a.count, b.count)) <= 0.5
    }

    static func meaningfulCaseChange(_ a: String, _ b: String) -> Bool {
        // Capitalizing or lowercasing just the first letter is usually sentence position, not spelling.
        a.dropFirst() != b.dropFirst() && a.count >= 2
    }

    static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        var prev = Array(0...b.count)
        for (i, ca) in a.enumerated() {
            var cur = [i + 1]
            for (j, cb) in b.enumerated() {
                cur.append(min(prev[j] + (ca == cb ? 0 : 1), prev[j + 1] + 1, cur[j] + 1))
            }
            prev = cur
        }
        return prev[b.count]
    }
}
