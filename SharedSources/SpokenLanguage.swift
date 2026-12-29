import Foundation
import NaturalLanguage

/// Decides from a short transcript whether someone is speaking English. The live preview
/// model only knows English and turns other languages into nonsense, so the check runs on a
/// multilingual transcript of the first seconds.
public enum SpokenLanguage {
    public enum Verdict: Equatable {
        case english
        /// BCP-47 code and the name in the user's locale, e.g. ("de", "German").
        case other(code: String, name: String)
        /// Too little text, or no language clearly ahead.
        case unsure
    }

    static let minimumWords = 4
    static let minimumConfidence = 0.6

    public static func verdict(for transcript: String) -> Verdict {
        let words = transcript.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
        guard words.count >= minimumWords else { return .unsure }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(transcript)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= minimumConfidence else { return .unsure }
        if language == .english { return .english }
        let name = Locale.current.localizedString(forLanguageCode: language.rawValue) ?? language.rawValue
        return .other(code: language.rawValue, name: name)
    }
}
