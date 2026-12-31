import XCTest
@testable import SharedModels

final class SpeechTempoTests: XCTestCase {
    private func tone(seconds: Double, rate: Int = 24000, hz: Double = 220) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { Float(sin(2 * .pi * hz * Double($0) / Double(rate))) * 0.5 }
    }

    func testFasterRateShortensTheAudio() {
        let input = tone(seconds: 2)
        let output = SpeechTempo.stretch(input, sampleRate: 24000, rate: 1.25)
        XCTAssertEqual(Double(output.count), Double(input.count) / 1.25, accuracy: Double(input.count) * 0.03)
    }

    func testSlowerRateLengthensTheAudio() {
        let input = tone(seconds: 1)
        let output = SpeechTempo.stretch(input, sampleRate: 24000, rate: 0.8)
        XCTAssertEqual(Double(output.count), Double(input.count) / 0.8, accuracy: Double(input.count) * 0.03)
    }

    func testStretchedAudioIsNotSilent() {
        let output = SpeechTempo.stretch(tone(seconds: 2), sampleRate: 24000, rate: 1.15)
        let middle = output[output.count / 4 ..< output.count * 3 / 4]
        let rms = sqrt(middle.reduce(0) { $0 + $1 * $1 } / Float(middle.count))
        XCTAssertGreaterThan(rms, 0.1)
    }

    func testRateOfOneLeavesTheAudioAlone() {
        let input = tone(seconds: 0.5)
        XCTAssertEqual(SpeechTempo.stretch(input, sampleRate: 24000, rate: 1.0), input)
    }
}
