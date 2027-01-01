import XCTest
@testable import SharedModels

final class PodcastAudioStreamTests: XCTestCase {
    func testPiecesAreJoinedInOrder() {
        var part = PodcastStreamedPart(sampleRate: 4)
        XCTAssertEqual(part.append(seq: 0, pcm: [1, 2]), 2)
        XCTAssertEqual(part.append(seq: 1, pcm: [3, 4, 5]), 3)
        XCTAssertEqual(part.samples, [1, 2, 3, 4, 5])
        XCTAssertEqual(part.duration, 1.25)
    }

    func testRestartSkipsTheSamplesAlreadyHeld() {
        var part = PodcastStreamedPart(sampleRate: 4)
        part.append(seq: 0, pcm: [1, 2, 3])
        // After a reconnect the server generates the part again from seq 0.
        XCTAssertEqual(part.append(seq: 0, pcm: [1, 2]), 0)
        XCTAssertEqual(part.append(seq: 1, pcm: [3, 4]), 1)
        XCTAssertEqual(part.append(seq: 2, pcm: [5]), 1)
        XCTAssertEqual(part.samples, [1, 2, 3, 4, 5])
    }

    func testRestartClearsCompletionUntilTheNewEnd() {
        var part = PodcastStreamedPart(sampleRate: 4)
        part.append(seq: 0, pcm: [1])
        part.finish()
        part.append(seq: 0, pcm: [1])
        XCTAssertFalse(part.isComplete)
    }

    func testPlaysFromOneSecondOrWhenComplete() {
        var part = PodcastStreamedPart(sampleRate: 4)
        XCTAssertFalse(part.canPlay(queued: 0.99))
        XCTAssertTrue(part.canPlay(queued: 1.0))
        part.finish()
        XCTAssertTrue(part.canPlay(queued: 0.1))
    }

    func testDecodesLittleEndianInt16() {
        let bytes = Data([0x01, 0x00, 0xFF, 0xFF, 0x00, 0x80])
        XCTAssertEqual(PodcastStreamedPart.decodePCM(base64: bytes.base64EncodedString()), [1, -1, Int16.min])
        XCTAssertNil(PodcastStreamedPart.decodePCM(base64: Data([0x01]).base64EncodedString()))
        XCTAssertNil(PodcastStreamedPart.decodePCM(base64: "not base64!"))
    }

    func testWavHeaderDescribesTheSamples() {
        var part = PodcastStreamedPart(sampleRate: 24000)
        part.append(seq: 0, pcm: [1, -1])
        let wav = part.wavData()
        XCTAssertEqual(wav.count, 44 + 4)
        XCTAssertEqual(String(decoding: wav.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: wav[8..<12], as: UTF8.self), "WAVE")
        let sampleRate = wav[24..<28].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        XCTAssertEqual(UInt32(littleEndian: sampleRate), 24000)
        XCTAssertEqual(Array(wav.suffix(4)), [0x01, 0x00, 0xFF, 0xFF])
    }

    private func line(_ speaker: String, _ sentences: [String], _ start: TimeInterval?) -> PodcastTimeline.Line {
        .init(speaker: speaker, sentences: sentences, start: start)
    }

    func testSentencesAreSpreadOverTheirTurn() {
        let timeline = PodcastTimeline(lines: [
            line("A", [String(repeating: "a", count: 30), String(repeating: "b", count: 10)], 0.3),
            line("B", ["Short one."], 8.0),
        ], duration: 10)
        XCTAssertEqual(timeline.sentences.map(\.start), [0.3, 0.3 + 7.7 * 30 / 40, 8.0])
        XCTAssertEqual(timeline.sentence(at: 7.9)?.index, 1)
        XCTAssertEqual(timeline.sentence(at: 8.0)?.line, 1)
        XCTAssertEqual(timeline.sentence(at: 0)?.line, 0)
    }

    func testALineWithoutAStartContinuesTheTurn() {
        let timeline = PodcastTimeline(lines: [
            line("A", ["one two three four"], 0.2),
            line("A", ["five six seven eight"], nil),
            line("B", ["nine"], 4.2),
        ], duration: 6)
        XCTAssertEqual(timeline.sentences[1].start, 0.2 + 4.0 * 18 / 38, accuracy: 0.001)
        XCTAssertEqual(timeline.lastLineOfTurn(containing: 0), 1)
        XCTAssertEqual(timeline.lastLineOfTurn(containing: 2), 2)
    }

    func testTheLastTurnEndsAtFifteenCharactersASecondUntilTheLengthIsKnown() {
        let lines = [line("A", ["x"], 0), line("B", [String(repeating: "y", count: 15), String(repeating: "z", count: 15)], 5)]
        XCTAssertEqual(PodcastTimeline(lines: lines, duration: nil).sentences.last?.start, 6)
        XCTAssertEqual(PodcastTimeline(lines: lines, duration: 9).sentences.last?.start, 7)
    }

    func testWithoutStartsTheTimesAreEstimatedFromTheText() {
        let timeline = PodcastTimeline(lines: [
            line("A", [String(repeating: "a", count: 30)], nil),
            line("A", [String(repeating: "b", count: 30)], nil),
        ], duration: 10)
        XCTAssertEqual(timeline.sentences.map(\.start), [0, 5])
        XCTAssertEqual(PodcastTimeline.estimatedDuration([line("A", [String(repeating: "a", count: 30)], nil)]), 2)
    }
}
