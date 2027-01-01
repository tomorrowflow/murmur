import Foundation

/// The dictionary as a CSV file that Murmur and whishper-reloaded both read and write:
/// columns "Term", "Sounds like" (misheard spellings separated by "|") and "Context".
/// A term is a Word's "Write as"; each of its misheard spellings is one Word's "Heard as".
/// Snippets stay out: whishper has none, and long text would make it refuse the file.
public enum DictionaryCSV {
    public struct Term: Equatable, Sendable {
        public var term: String
        public var soundsLike: [String]
        public var context: String

        public init(term: String, soundsLike: [String] = [], context: String = "") {
            self.term = term
            self.soundsLike = soundsLike
            self.context = context
        }
    }

    public enum ReadError: Error, Equatable {
        case notUTF8
        /// Not a CSV file with a "Term" column.
        case noTermColumn
    }

    public struct ImportSummary: Equatable, Sendable {
        public var added = 0
        public var updated = 0
        /// Misheard spellings that already belong to another word.
        public var skipped: [String] = []
    }

    private static let columns = ["Term", "Sounds like", "Context"]
    /// Makes Excel read the file as UTF-8.
    private static let byteOrderMark = "\u{FEFF}"
    /// whishper refuses a whole file with a spelling shorter or longer than this.
    private static let lengthRange = 2...100

    // MARK: - Export

    /// The Words as terms, in alphabetical order. Spellings whishper would refuse are left
    /// out: a single letter, a "|", over 100 characters, or one spelling under two terms.
    public static func terms(from entries: [DictionaryEntry]) -> [Term] {
        var order: [String] = []
        var grouped: [String: (term: Term, spoken: [String])] = [:]
        for entry in entries where entry.kind == .word {
            let written = tidy(entry.written)
            let k = key(written)
            guard acceptable(written) else { continue }
            if grouped[k] == nil {
                order.append(k)
                grouped[k] = (Term(term: written), [])
            }
            grouped[k]!.spoken.append(tidy(entry.spoken))
            if grouped[k]!.term.context.isEmpty, let context = entry.context {
                grouped[k]!.term.context = tidy(context)
            }
        }
        // Terms claim their own spelling first, as whishper checks it.
        var claimed = Set(order)
        var terms: [Term] = []
        for k in order {
            var (term, spoken) = grouped[k]!
            for variant in spoken where acceptable(variant) && !claimed.contains(key(variant)) {
                claimed.insert(key(variant))
                term.soundsLike.append(variant)
            }
            terms.append(term)
        }
        return terms.sorted { $0.term.lowercased() < $1.term.lowercased() }
    }

    public static func write(_ terms: [Term]) -> Data {
        var text = byteOrderMark + row(columns)
        for term in terms {
            text += row([term.term, term.soundsLike.joined(separator: "|"), term.context])
        }
        return Data(text.utf8)
    }

    private static func row(_ fields: [String]) -> String {
        fields.map { field in
            let needsQuotes = field.contains { ",;\"\r\n".contains($0) } || field.hasPrefix(" ")
            return needsQuotes ? "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : field
        }.joined(separator: ",") + "\n"
    }

    // MARK: - Import

    /// Reads a file with at least a "Term" column; column order and capitals don't matter and
    /// other columns are ignored. Excel in some countries separates columns with ";".
    public static func read(_ data: Data) throws -> [Term] {
        guard var text = String(data: data, encoding: .utf8) else { throw ReadError.notUTF8 }
        if text.hasPrefix(byteOrderMark) { text.removeFirst() }
        let header = text.prefix { $0 != "\n" && $0 != "\r\n" }
        let separator: Character = header.filter { $0 == ";" }.count > header.filter { $0 == "," }.count ? ";" : ","
        var rows = parse(text, separator: separator)
        guard !rows.isEmpty else { throw ReadError.noTermColumn }
        var column: [String: Int] = [:]
        for (i, name) in rows.removeFirst().enumerated() {
            column[name.trimmingCharacters(in: .whitespaces).lowercased()] = i
        }
        guard column["term"] != nil else { throw ReadError.noTermColumn }
        return rows.compactMap { row in
            func cell(_ name: String) -> String {
                guard let i = column[name], i < row.count else { return "" }
                return row[i]
            }
            let term = tidy(cell("term"))
            guard !term.isEmpty else { return nil }
            let variants = cell("sounds like").split(separator: "|").map { tidy(String($0)) }.filter { !$0.isEmpty }
            return Term(term: term, soundsLike: variants, context: tidy(cell("context")))
        }
    }

    /// RFC 4180 records: quoted fields may hold separators, quotes ("") and line breaks.
    static func parse(_ text: String, separator: Character) -> [[String]] {
        let chars = Array(text)
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var i = 0
        while i < chars.count {
            let c = chars[i]
            i += 1
            if quoted {
                if c == "\"" {
                    if i < chars.count && chars[i] == "\"" {
                        field.append("\"")
                        i += 1
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(c)
                }
                continue
            }
            switch c {
            case "\"" where field.isEmpty:
                quoted = true
            case separator:
                row.append(field); field = ""
            case "\n", "\r\n", "\r":
                row.append(field); field = ""
                rows.append(row); row = []
            default:
                field.append(c)
            }
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows.filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
    }

    /// Adds imported terms to the entries. A term that exists (in any capitals) gets the
    /// imported spelling, keeps its misheard spellings beside the imported ones, and gets the
    /// imported context unless that is empty — as whishper merges an import.
    public static func merge(_ terms: [Term], into entries: [DictionaryEntry]) -> (entries: [DictionaryEntry], summary: ImportSummary) {
        var entries = entries
        var summary = ImportSummary()
        for term in terms {
            let k = key(term.term)
            let existing = entries.indices.filter { entries[$0].kind == .word && key(entries[$0].written) == k }
            let context = term.context.isEmpty ? nil : term.context
            for i in existing {
                entries[i].written = term.term
                if let context { entries[i].context = context }
            }
            var added: [DictionaryEntry] = []
            for variant in term.soundsLike {
                let owner = entries.first { $0.kind == .word && !$0.spoken.isEmpty && key($0.spoken) == key(variant) }
                if let owner {
                    if key(owner.written) != k { summary.skipped.append(variant) }
                    continue
                }
                guard !added.contains(where: { key($0.spoken) == key(variant) }) else { continue }
                added.append(DictionaryEntry(kind: .word, spoken: variant, written: term.term,
                                             context: context ?? existing.first.flatMap { entries[$0].context }))
            }
            if existing.isEmpty && added.isEmpty {
                added.append(DictionaryEntry(kind: .word, spoken: "", written: term.term, context: context))
            }
            entries.append(contentsOf: added)
            if existing.isEmpty { summary.added += 1 } else { summary.updated += 1 }
        }
        return (entries, summary)
    }

    // MARK: - Helpers

    private static func tidy(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// How whishper compares spellings: letters, digits and marks, in lowercase.
    public static func key(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter {
            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) || CharacterSet.nonBaseCharacters.contains($0)
        }.map(Character.init))
    }

    private static func acceptable(_ s: String) -> Bool {
        !s.contains("|") && key(s).count >= lengthRange.lowerBound && s.count <= lengthRange.upperBound
    }
}
