import Foundation

/// "Scratch that" while dictating: drops the sentence before the cue, so a
/// spoken correction never needs the LLM cleanup to be on.
public enum Backtrack {
    public static let cues = ["scratch that", "strike that", "delete that", "streich das", "vergiss das"]

    /// `text` with each cue and the sentence it follows removed.
    public static func apply(_ text: String) -> String {
        var result = text
        while let cue = firstCue(in: result) {
            let before = result[..<cue.lowerBound]
            // The sentence being taken back starts after the last finished sentence before the cue.
            let trimmedBefore = before.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ",;:")))
            let body = trimmedBefore.hasSuffix(".") || trimmedBefore.hasSuffix("!") || trimmedBefore.hasSuffix("?")
                ? String(trimmedBefore.dropLast()) : trimmedBefore
            let keepEnd = body.lastIndex(where: { ".!?\n".contains($0) }).map { body.index(after: $0) } ?? body.startIndex
            let kept = String(body[..<keepEnd])
            // Drop the cue's own trailing punctuation.
            var after = result[cue.upperBound...]
            while let c = after.first, ".,!?;: ".contains(c) { after = after.dropFirst() }
            result = [kept.trimmingCharacters(in: .whitespaces), capitalizedFirst(String(after))]
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
        return result
    }

    private static func firstCue(in text: String) -> Range<String.Index>? {
        cues.compactMap { cue -> Range<String.Index>? in
            var search = text.startIndex..<text.endIndex
            while let r = text.range(of: cue, options: [.caseInsensitive, .diacriticInsensitive], range: search) {
                let startsWord = r.lowerBound == text.startIndex || !text[text.index(before: r.lowerBound)].isLetter
                let endsWord = r.upperBound == text.endIndex || !text[r.upperBound].isLetter
                if startsWord && endsWord { return r }
                search = r.upperBound..<text.endIndex
            }
            return nil
        }.min { $0.lowerBound < $1.lowerBound }
    }

    private static func capitalizedFirst(_ s: String) -> String {
        guard let first = s.first else { return s }
        return first.uppercased() + s.dropFirst()
    }
}
