import Foundation
import SharedModels

/// Final touches on every transcript (dictation, OpenClaw, calls): the Dictionary's words,
/// enclosing quotes stripped, bullet formatting removed.
///
/// Find-and-replace pairs used to live in `config.json`, which an installed Murmur never
/// found (its working directory is "/"). They are now Dictionary entries; `legacyReplacements`
/// reads the old file once so `PersonalDictionaryStore` can import it.
class TextReplacements {
    static let shared = TextReplacements()

    private struct LegacyConfig: Decodable { var textReplacements: [String: String] }

    /// Where an old `config.json` may be: the working directory, the app bundle, Application Support.
    static var legacyConfigCandidates: [URL] {
        let fm = FileManager.default
        var urls = [URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("config.json")]
        if let resourceURL = Bundle.main.resourceURL {
            urls.append(resourceURL.appendingPathComponent("config.json"))
        }
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            urls.append(appSupport.appendingPathComponent("Murmur/config.json"))
        }
        return urls
    }

    /// The pairs from every old `config.json` found, later files winning.
    static func legacyReplacements() -> [String: String] {
        legacyConfigCandidates.reduce(into: [:]) { result, url in
            guard let data = try? Data(contentsOf: url),
                  let config = try? JSONDecoder().decode(LegacyConfig.self, from: data) else { return }
            result.merge(config.textReplacements) { _, new in new }
        }
    }

    /// Process text: apply the Dictionary's words, strip enclosing quotes, and clean formatting.
    func processText(_ text: String) -> String {
        var result = PersonalDictionary.applyWords(text, entries: PersonalDictionaryStore.snapshot)

        // Remove enclosing quotation marks if the entire string is wrapped in them
        result = stripEnclosingQuotes(result)

        // Clean up bullet point formatting (leading hyphens and continuation spaces)
        result = cleanBulletFormatting(result)

        return result
    }

    /// Removes leading hyphens and continuation line spaces from transcription output
    private func cleanBulletFormatting(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")

        for i in 0..<lines.count {
            var line = lines[i]

            // Remove leading "- " (hyphen followed by space) from lines
            if line.hasPrefix("- ") {
                line = String(line.dropFirst(2))
            }

            // Remove single leading space (continuation line formatting)
            if line.hasPrefix(" ") && !line.hasPrefix("  ") {
                line = String(line.dropFirst(1))
            }

            lines[i] = line
        }

        return lines.joined(separator: "\n")
    }

    /// Removes quotation marks if they enclose the entire string
    private func stripEnclosingQuotes(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)

        // Check for various quote pairs
        let quotePairs: [(String, String)] = [
            ("\"", "\""),           // straight double quotes
            ("'", "'"),             // straight single quotes
            ("\u{201C}", "\u{201D}"), // curly double quotes " "
            ("\u{2018}", "\u{2019}"), // curly single quotes ' '
        ]

        for (open, close) in quotePairs {
            if trimmed.hasPrefix(open) && trimmed.hasSuffix(close) && trimmed.count > open.count + close.count {
                let startIndex = trimmed.index(trimmed.startIndex, offsetBy: open.count)
                let endIndex = trimmed.index(trimmed.endIndex, offsetBy: -close.count)
                return String(trimmed[startIndex..<endIndex])
            }
        }

        return text
    }
}
