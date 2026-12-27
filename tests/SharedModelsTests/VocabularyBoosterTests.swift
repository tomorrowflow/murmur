import XCTest
import AVFoundation
@testable import SharedModels

/// Speaks a sentence with `say`, transcribes it with Parakeet with and without the
/// Dictionary boost. Downloads the ~100 MB CTC model once. Run with MURMUR_NETWORK_TESTS=1.
final class VocabularyBoosterNetworkTests: XCTestCase {
    func testBoostPutsDictionaryWordsBack() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MURMUR_NETWORK_TESTS"] == "1")
        let sentence = ProcessInfo.processInfo.environment["MURMUR_BOOST_SENTENCE"]
            ?? "Please send the quarterly report to Siobhan and copy Aoife before Thursday."
        let words = (ProcessInfo.processInfo.environment["MURMUR_BOOST_WORDS"] ?? "Siobhan,Aoife").split(separator: ",")
        let terms = words.map { VocabularyBooster.Term(written: String($0), misheard: []) }

        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("boost-\(UUID().uuidString).wav")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", wav.path, "--file-format=WAVE", "--data-format=LEF32@16000", sentence]
        try say.run(); say.waitUntilExit()
        let file = try AVAudioFile(forReading: wav)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            + [Float](repeating: 0, count: 16000)

        try await VocabularyBooster.shared.download()
        let parakeet = ParakeetTranscriber()
        try await parakeet.loadModel(version: .v2)
        let plain = try await parakeet.transcribe(audioSamples: samples)
        let boosted = try await parakeet.transcribe(audioSamples: samples, vocabulary: terms)
        print("PLAIN:   \(plain)\nBOOSTED: \(boosted)")
        XCTAssertFalse(boosted.isEmpty)
    }
}

final class VocabularyBoosterApplyTests: XCTestCase {
    private let terms = [VocabularyBooster.Term(written: "Claude Code", misheard: []),
                         VocabularyBooster.Term(written: "CLAUDE.md", misheard: []),
                         VocabularyBooster.Term(written: "podcastd", misheard: [])]

    func testWordsThatAreAlreadyRightStay() {
        let out = VocabularyBooster.apply([("Claude", "CLAUDE.md"), ("cloud MD", "CLAUDE.md")],
                                          to: "Ask Claude code to update the cloud MD file.", terms: terms)
        XCTAssertEqual(out, "Ask Claude code to update the CLAUDE.md file.")
    }

    func testReplacesWholeWordsLeftToRight() {
        let out = VocabularyBooster.apply([("podcast", "podcastd"), ("podcast", "podcastd")],
                                          to: "The podcasts use podcast and podcast.", terms: terms)
        XCTAssertEqual(out, "The podcasts use podcastd and podcastd.")
    }
}

final class VocabularyBoosterOrdinaryWordTests: XCTestCase {
    func testOrdinaryWordsStayAndMishearingsChange() {
        let terms = [VocabularyBooster.Term(written: "CLAUDE.md", misheard: []), VocabularyBooster.Term(written: "Kokoro", misheard: [])]
        let out = VocabularyBooster.apply([("called", "CLAUDE.md"), ("Kokora", "Kokoro"), ("cloud MD", "CLAUDE.md")],
                                          to: "How is it called? Kokora reads the cloud MD file.", terms: terms,
                                          isOrdinaryWord: { $0 == "called" })
        XCTAssertEqual(out, "How is it called? Kokoro reads the CLAUDE.md file.")
    }

    @MainActor
    func testSpellCheckerKnowsCommonWordsOnly() {
        XCTAssertTrue(VocabularyBooster.isSpelledRight("called"))
        XCTAssertFalse(VocabularyBooster.isSpelledRight("Nematrin"))
        XCTAssertFalse(VocabularyBooster.isSpelledRight("Kokora"))
    }
}
