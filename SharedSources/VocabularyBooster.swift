import AppKit
import Foundation
import FluidAudio

/// Fixes Dictionary words in Parakeet's transcript at the source, from the audio.
///
/// A small second model (Parakeet CTC 110M, ~100 MB, English) listens for each word and
/// replaces a similar-sounding stretch of the transcript when the audio supports it
/// (FluidAudio's CTC keyword spotting, arXiv:2406.07096). The find-and-replace of the
/// Dictionary still runs afterwards; this catches mishearings nobody listed.
public actor VocabularyBooster {
    public static let shared = VocabularyBooster()

    public static let enabledKey = "dictionary.boostParakeet"
    public static let approximateBytes: Int64 = 100_000_000

    public static var modelFolder: URL { CtcModels.defaultCacheDirectory(for: .ctc110m) }
    public static var isDownloaded: Bool { CtcModels.modelsExist(at: modelFolder) }

    private var models: CtcModels?
    private var spotter: CtcKeywordSpotter?
    private var tokenizer: CtcTokenizer?
    /// The rescorer for one word list; rebuilt when the Dictionary changes.
    private var prepared: (terms: [Term], vocabulary: CustomVocabularyContext, rescorer: VocabularyRescorer)?

    /// A word to listen for: how it's written, and how the speech model tends to write it instead.
    public struct Term: Hashable, Sendable {
        public let written: String
        public let misheard: [String]
        public init(written: String, misheard: [String]) {
            self.written = written
            self.misheard = misheard
        }
    }

    public func download() async throws {
        try await CtcModels.download(variant: .ctc110m)
    }

    /// Frees the model's memory; the next `rescore` loads it again.
    public func unload() {
        models = nil
        spotter = nil
        tokenizer = nil
        prepared = nil
    }

    /// `transcript` with Dictionary words put back where the audio says they were spoken.
    /// Returns the transcript unchanged when there are no words, no timings or no model.
    public func rescore(transcript: String, tokenTimings: [TokenTiming], samples: [Float], terms: [Term]) async -> String {
        guard !terms.isEmpty, !tokenTimings.isEmpty, Self.isDownloaded else { return transcript }
        do {
            let (vocabulary, rescorer, spotter) = try await prepare(terms)
            let spot = try await spotter.spotKeywordsWithLogProbs(audioSamples: samples, customVocabulary: vocabulary, minScore: nil)
            guard !spot.logProbs.isEmpty else { return transcript }
            let config = ContextBiasingConstants.rescorerConfig(forVocabSize: vocabulary.terms.count)
            let output = rescorer.ctcTokenRescore(
                transcript: transcript, tokenTimings: tokenTimings, logProbs: spot.logProbs,
                frameDuration: spot.frameDuration, cbw: config.cbw, marginSeconds: 0.5,
                minSimilarity: config.minSimilarity)
            let accepted = output.replacements.compactMap { r -> (String, String)? in
                guard r.shouldReplace, let word = r.replacementWord else { return nil }
                return (r.originalWord, word)
            }
            let singleWords = Set(accepted.map(\.0).filter { !$0.contains(" ") })
            let correct = await MainActor.run { Set(singleWords.filter(Self.isSpelledRight)) }
            let result = Self.apply(accepted, to: transcript, terms: terms, isOrdinaryWord: correct.contains)
            if result != transcript { print("Dictionary boost: \"\(transcript)\" → \"\(result)\"") }
            return result
        } catch {
            print("Dictionary boost failed, keeping Parakeet's text: \(error)")
            return transcript
        }
    }

    /// `transcript` with each accepted (heard, word) pair replaced at its first whole-word
    /// occurrence, left to right. A heard word that is itself a word of a Dictionary entry is
    /// kept: it was already right ("Claude" of "Claude Code" must not become "CLAUDE.md").
    /// Whether macOS's English spell checker knows `word`. Call on the main thread.
    @MainActor
    static func isSpelledRight(_ word: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: "en", wrap: false,
                                            inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }

    /// A single heard word that is an ordinary word (`isOrdinaryWord`) is kept too: the
    /// model sounds alike more often than it is wrong ("called" is not "CLAUDE.md").
    static func apply(_ replacements: [(heard: String, word: String)], to transcript: String, terms: [Term],
                      isOrdinaryWord: (String) -> Bool = { _ in false }) -> String {
        let correctWords = Set(terms.flatMap { $0.written.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) })
        var result = transcript
        var searchFrom = result.startIndex
        for (heard, word) in replacements {
            let heardWords = heard.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            if !heardWords.isEmpty, heardWords.allSatisfy(correctWords.contains) { continue }
            if isOrdinaryWord(heard) { continue }
            guard let range = wholeWordRange(of: heard, in: result, from: searchFrom) else { continue }
            result.replaceSubrange(range, with: word)
            searchFrom = result.index(range.lowerBound, offsetBy: word.count, limitedBy: result.endIndex) ?? result.endIndex
        }
        return result
    }

    private static func wholeWordRange(of phrase: String, in text: String, from start: String.Index) -> Range<String.Index>? {
        var search = start..<text.endIndex
        while let r = text.range(of: phrase, options: [.caseInsensitive], range: search) {
            let before = r.lowerBound == text.startIndex || !text[text.index(before: r.lowerBound)].isLetter
            let after = r.upperBound == text.endIndex || !text[r.upperBound].isLetter
            if before && after { return r }
            search = r.upperBound..<text.endIndex
        }
        return nil
    }

    private func prepare(_ terms: [Term]) async throws -> (CustomVocabularyContext, VocabularyRescorer, CtcKeywordSpotter) {
        if models == nil {
            models = try await CtcModels.load(from: Self.modelFolder, variant: .ctc110m)
            tokenizer = try await CtcTokenizer.load(from: Self.modelFolder)
            spotter = models.map { CtcKeywordSpotter(models: $0, blankId: $0.vocabulary.count) }
        }
        guard let tokenizer, let spotter else { throw CancellationError() }
        if let prepared, prepared.terms == terms { return (prepared.vocabulary, prepared.rescorer, spotter) }

        let vocabulary = CustomVocabularyContext(terms: terms.compactMap { term in
            let ids = tokenizer.encode(term.written)
            guard !ids.isEmpty else { return nil }
            return CustomVocabularyTerm(text: term.written, aliases: term.misheard.isEmpty ? nil : term.misheard, ctcTokenIds: ids)
        })
        let rescorer = try await VocabularyRescorer.create(
            spotter: spotter, vocabulary: vocabulary, config: .default, ctcModelDirectory: Self.modelFolder)
        prepared = (terms, vocabulary, rescorer)
        return (vocabulary, rescorer, spotter)
    }
}
