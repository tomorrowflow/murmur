import Foundation

/// One message for dictionary learning, in the JSON Lines file that scripts/collect-dictations.py,
/// the History export and the Claude Code hook all write ("murmur-dictations", version 1).
public struct DictationRecord: Codable, Equatable, Sendable {
    /// claude-code, claude-ai, murmur or claude-code-hook.
    public var source: String
    /// ISO 8601.
    public var time: String?
    /// What was sent or pasted.
    public var text: String
    /// What the speech model wrote, before the LLM cleanup.
    public var raw: String?
    /// The start of Claude's answer, which usually spells the words that were meant.
    public var reply: String?
    /// The app Murmur pasted into.
    public var app: String?

    public init(source: String, time: String? = nil, text: String, raw: String? = nil, reply: String? = nil, app: String? = nil) {
        self.source = source
        self.time = time
        self.text = text
        self.raw = raw
        self.reply = reply
        self.app = app
    }
}

public enum DictationRecords {
    public static let format = "murmur-dictations"
    public static let version = 1
    /// Of Claude's reply kept as evidence, as in the script.
    public static let replyLimit = 800
    static let textRange = 12...6000

    /// A message a person could have dictated: not a command, tool output or long paste.
    public static func isSpoken(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard textRange.contains(t.count) else { return false }
        return !["<", "Caveat:", "[Request interrupted", "This session is being continued"].contains { t.hasPrefix($0) }
    }

    public static func jsonl(_ records: [DictationRecord], created: Date = Date()) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let header: [String: Any] = ["format": format, "version": version,
                                     "created": ISO8601DateFormatter().string(from: created), "records": records.count]
        var data = (try? JSONSerialization.data(withJSONObject: header, options: [.sortedKeys])) ?? Data()
        data.append(0x0A)
        for record in records {
            if let line = try? encoder.encode(record) {
                data.append(line)
                data.append(0x0A)
            }
        }
        return data
    }

    /// The records of one file; the header and lines that aren't records are skipped.
    public static func read(_ data: Data) -> [DictationRecord] {
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { line in
            guard let record = try? decoder.decode(DictationRecord.self, from: Data(line)),
                  !record.text.isEmpty else { return nil }
            return record
        }
    }

    /// Splits records into batches of at most `maxCharacters` of JSON, for one LLM request each.
    public static func batches(_ records: [DictationRecord], maxCharacters: Int) -> [[DictationRecord]] {
        var batches: [[DictationRecord]] = []
        var current: [DictationRecord] = []
        var size = 0
        for record in records {
            let length = record.text.count + (record.raw?.count ?? 0) + (record.reply?.count ?? 0) + 80
            if !current.isEmpty && size + length > maxCharacters {
                batches.append(current)
                current = []
                size = 0
            }
            current.append(record)
            size += length
        }
        if !current.isEmpty { batches.append(current) }
        return batches
    }

    /// True when `prompt` is, give or take edits, a text Murmur pasted: most of its words match.
    public static func matchesDictation(_ prompt: String, dictated: String) -> Bool {
        func words(_ s: String) -> [String] {
            s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let p = words(prompt), d = Set(words(dictated))
        guard p.count >= 3, !d.isEmpty else { return false }
        return Double(p.filter(d.contains).count) / Double(p.count) >= 0.6
    }
}

/// The instructions that turn dictated messages into a dictionary CSV. The same text is in
/// docs/DICTIONARY-FROM-CHATS.md for use in Claude Code or on claude.ai; a test keeps them equal.
extension DictationRecords {
    /// The words around the first place `phrase` was said, as the speech model wrote it:
    /// in the sent text, or else in the raw transcript the cleanup corrected.
    public static func example(of phrase: String, in records: [DictationRecord], radius: Int = 50) -> String? {
        for record in records {
            if let found = excerpt(of: phrase, in: record.text, radius: radius) { return found }
        }
        for record in records {
            if let raw = record.raw, let found = excerpt(of: phrase, in: raw, radius: radius) { return found }
        }
        return nil
    }

    /// About `radius` characters on each side of `phrase`, cut at word boundaries. Matches whole
    /// words only, ignoring case and accents.
    public static func excerpt(of phrase: String, in text: String, radius: Int = 50) -> String? {
        let phrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return nil }
        var searchRange = text.startIndex..<text.endIndex
        while let match = text.range(of: phrase, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange) {
            let before = match.lowerBound > text.startIndex ? text[text.index(before: match.lowerBound)] : " "
            let after = match.upperBound < text.endIndex ? text[match.upperBound] : " "
            guard before.isLetter || before.isNumber || after.isLetter || after.isNumber else {
                return snippet(around: match, in: text, radius: radius)
            }
            searchRange = match.upperBound..<text.endIndex
        }
        return nil
    }

    private static func snippet(around match: Range<String.Index>, in text: String, radius: Int) -> String {
        var start = text.index(match.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
        var end = text.index(match.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
        // Cut inside a word: move to the next whole word.
        if start > text.startIndex, !text[text.index(before: start)].isWhitespace,
           let space = text[start..<match.lowerBound].firstIndex(where: \.isWhitespace) {
            start = text.index(after: space)
        }
        if end < text.endIndex, !text[end].isWhitespace,
           let space = text[match.upperBound..<end].lastIndex(where: \.isWhitespace) {
            end = space
        }
        let body = text[start..<end].split(whereSeparator: \.isNewline).joined(separator: " ")
        return (start > text.startIndex ? "…" : "") + body + (end < text.endIndex ? "…" : "")
    }
}

public enum DictionaryLearningPrompt {
    public static let instructions = """
    The attached .jsonl files hold messages I dictated with speech recognition, one JSON object
    per line after a header line. Fields: "text" is what was sent; "raw" (if present) is what
    the speech model wrote before an LLM cleaned it up; "reply" is the start of Claude's answer;
    "source" is claude-code, claude-ai or murmur.

    Find the words and phrases the speech recognition got wrong, and write a dictionary for
    them. Good evidence, strongest first:
    1. The reply spells a name or term differently from the message ("cloud code" → "Claude Code").
    2. "raw" and "text" differ in a way that fixes a name.
    3. The same wrong spelling comes up in several messages where the meaning is clear.

    Rules:
    - Only misheard names, product names, technical terms and phrases. Not grammar, typos you
      made at a keyboard, or style.
    - Keep a misheard spelling only if it can never mean anything else where I write. "cloud
      code" is fine for me; "cloud" alone is not, because I also mean a real cloud.
    - Write each term the way its owner writes it (CLAUDE.md, GitHub, macOS).
    - One misheard spelling belongs to one term only. Drop spellings that are one letter, contain
      "|", or are longer than 100 characters.
    - If a dictionary.csv is attached, keep all of its rows, add new misheard spellings to the
      terms it has, and add new terms.

    Read every file completely; if a file is large, read it in parts.

    Answer with a CSV file named dictionary.csv and nothing else in it:
    - Header: Term,Sounds like,Context
    - Sounds like: the misheard spellings, separated by "|"
    - Context: a few words on what the term is (a tool, a colleague, a company)
    - Quote a field that contains a comma or a quote, doubling the quotes inside it.

    After the file, list the 10 corrections with the best evidence, each with one message it
    came from, so I can check them.
    """

    /// One request: the instructions, the messages and, to extend rather than repeat it, the dictionary.
    public static func user(records: [DictationRecord], dictionaryCSV: Data?) -> String {
        var text = instructions + "\n\n<file name=\"dictations.jsonl\">\n"
        text += String(decoding: DictationRecords.jsonl(records), as: UTF8.self)
        text += "</file>\n"
        if let dictionaryCSV {
            text += "\n<file name=\"dictionary.csv\">\n" + String(decoding: dictionaryCSV, as: UTF8.self) + "</file>\n"
        }
        return text
    }

    public static let system = "You build speech-recognition dictionaries from a person's dictated messages. Follow the instructions exactly."

    /// Folding a dictionary that grew over time: duplicates and near-duplicates become one term.
    public static let tidyInstructions = """
    The attached dictionary.csv maps misheard spellings ("Sounds like", separated by "|") to the
    term that was meant, with a short Context. It grew over time and has duplicates.

    Merge the rows that mean the same term into one row: keep the spelling the term's owner uses,
    join all misheard spellings, and keep the most useful context. Also move a misheard spelling
    that is itself a row of its own into the term it belongs to. Don't add new terms or spellings,
    and don't drop any spelling unless it is now the term itself.

    Answer with the complete CSV and nothing else: header Term,Sounds like,Context; quote a field
    that contains a comma or a quote, doubling the quotes inside it.
    """

    /// The CSV in an answer: the contents of a ```csv block, or the answer from its header on.
    public static func csv(in answer: String) -> Data? {
        if let fence = answer.range(of: "```csv") ?? answer.range(of: "```"),
           let end = answer.range(of: "```", range: fence.upperBound..<answer.endIndex) {
            return Data(answer[fence.upperBound..<end.lowerBound].trimmingCharacters(in: .newlines).utf8)
        }
        guard let header = answer.range(of: "Term,", options: .caseInsensitive) else { return nil }
        let body = answer[header.lowerBound...].prefix { _ in true }
        // Stop at the first blank line: prose follows the file.
        let csv = body.components(separatedBy: "\n\n").first ?? String(body)
        return Data(csv.utf8)
    }
}
