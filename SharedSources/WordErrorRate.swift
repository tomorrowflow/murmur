import Foundation

/// Word error rate: word-level edit distance divided by the reference length.
/// Case and punctuation are ignored, so "Hello, world." equals "hello world".
public enum WordErrorRate {
    public static func normalize(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
    }

    public static func compute(reference: String, hypothesis: String) -> Double {
        let ref = normalize(reference), hyp = normalize(hypothesis)
        guard !ref.isEmpty else { return hyp.isEmpty ? 0 : 1 }
        var prev = Array(0...hyp.count)
        for i in 1...ref.count {
            var cur = [i] + Array(repeating: 0, count: hyp.count)
            for j in stride(from: 1, through: hyp.count, by: 1) {
                let sub = prev[j - 1] + (ref[i - 1] == hyp[j - 1] ? 0 : 1)
                cur[j] = min(sub, prev[j] + 1, cur[j - 1] + 1)
            }
            prev = cur
        }
        return Double(prev[hyp.count]) / Double(ref.count)
    }
}
