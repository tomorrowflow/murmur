import Foundation

/// Hesitation sounds the speech model writes out ("um", "ähm", "hmmm"), removed
/// without the LLM. Words that can carry meaning (like, so, well, mhm for yes,
/// German "er") are left to the LLM cleanup.
public enum FillerWords {
    /// One pattern per sound, each letter stretchable: um, umm, uh, uhm, uhhm,
    /// erm, ehm, hm, hmm, mm, mmm, äh, ähm, öh, öhm.
    static let pattern = "u+h+m*|u+m+|e+r+m+|e+h+m+|h+m+|m{2,}|ä+h+m*|ö+h+m*"

    private static let regex = try! NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{N}'’-])(?:\(pattern))(?![\\p{L}\\p{N}'’-])",
        options: [.caseInsensitive])

    public static func remove(_ text: String) -> String {
        var result = text
        // Back to front, so earlier ranges stay valid while later ones are replaced.
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            result = removing(range, from: result)
        }
        // Nothing but fillers: nothing to paste, not a lone period.
        return result.contains(where: { $0.isLetter || $0.isNumber }) ? result : ""
    }

    /// `text` without the filler at `range`, its spaces and the comma that set it off.
    private static func removing(_ range: Range<String.Index>, from text: String) -> String {
        var start = range.lowerBound
        var end = range.upperBound

        // A comma, dash or ellipsis right after the filler belongs to it ("um, I think").
        // A single period still ends the sentence, so it stays; "..." trails off and goes.
        while end < text.endIndex, ",…-–.".contains(text[end]) { end = text.index(after: end) }
        if text[range.upperBound..<end].hasSuffix("."), !text[range.upperBound..<end].hasSuffix("..") {
            end = text.index(before: end)
        }
        while end < text.endIndex, text[end].isWhitespace { end = text.index(after: end) }
        while start > text.startIndex, text[text.index(before: start)].isWhitespace { start = text.index(before: start) }

        let before = text[..<start]
        var after = String(text[end...])
        let previous = before.last

        if previous == nil || ".!?\n".contains(previous!) {
            // Starts a sentence: the next word takes over the capital.
            after = capitalizedFirst(after)
            return before.isEmpty ? after : before + (after.isEmpty ? "" : " ") + after
        }
        if previous == "," {
            // "So, um, I" → "So, I"; "Well, um." → "Well."
            if let next = after.first, ".!?".contains(next) {
                return before.dropLast() + after
            }
            return before + (after.isEmpty ? "" : " ") + after
        }
        if let next = after.first, ".!?,;:".contains(next) {
            return before + after
        }
        return before + (after.isEmpty ? "" : " ") + after
    }

    private static func capitalizedFirst(_ s: String) -> String {
        guard let first = s.first else { return s }
        return first.uppercased() + s.dropFirst()
    }
}
