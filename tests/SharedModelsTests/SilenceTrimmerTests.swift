import XCTest
@testable import SharedModels

final class SilenceTrimmerTests: XCTestCase {
    let rate = 16000.0

    /// A tone burst standing in for speech, with a little noise everywhere like a real room.
    func clip(_ parts: [(seconds: Double, speech: Bool)], speechAmp: Float = 0.1) -> [Float] {
        var gen = SystemRandomNumberGenerator()
        var out: [Float] = []
        for part in parts {
            for n in 0..<Int(part.seconds * rate) {
                let noise = Float.random(in: -0.0005...0.0005, using: &gen)
                out.append(part.speech ? speechAmp * sin(Float(n) * 0.2) + noise : noise)
            }
        }
        return out
    }

    func seconds(_ samples: [Float]) -> Double { Double(samples.count) / rate }

    func testLongPauseShrinksAndEdgesAreCut() {
        let audio = clip([(2, false), (1, true), (4, false), (1, true), (2, false)])
        let trimmed = SilenceTrimmer.trim(audio, sampleRate: rate)
        // 2 s speech + 4×0.25 s padding + 0.3 s kept pause ≈ 3.3 s (from 10 s)
        XCTAssertEqual(seconds(trimmed), 3.3, accuracy: 0.1)
    }

    func testShortPausesAreKept() {
        let audio = clip([(1, true), (0.5, false), (1, true)])
        XCTAssertEqual(seconds(SilenceTrimmer.trim(audio, sampleRate: rate)), 2.5, accuracy: 0.05)
    }

    func testQuietSpeechIsKept() {
        // -40 dBFS speech over a -66 dBFS room still counts.
        let audio = clip([(1, false), (2, true), (1, false)], speechAmp: 0.014)
        XCTAssertEqual(seconds(SilenceTrimmer.trim(audio, sampleRate: rate)), 2.5, accuracy: 0.1)
    }

    func testNoSpeechLeavesAudioAlone() {
        let audio = clip([(3, false)])
        XCTAssertEqual(SilenceTrimmer.trim(audio, sampleRate: rate).count, audio.count)
    }

    func testAllSpeechIsUnchangedInLength() {
        let audio = clip([(3, true)])
        XCTAssertEqual(seconds(SilenceTrimmer.trim(audio, sampleRate: rate)), 3, accuracy: 0.02)
    }

    func testClicksInAPauseDontKeepIt() {
        var audio = clip([(1, true), (4, false), (1, true)])
        // three 20 ms clicks in the pause
        for at in [1.8, 2.9, 4.1] {
            let i = Int(at * rate)
            for n in 0..<320 { audio[i + n] = 0.2 * sin(Float(n) * 0.9) }
        }
        // 2 s speech + 2×0.25 inner padding + 0.3 kept pause (starts and ends on speech, so no outer padding)
        XCTAssertEqual(seconds(SilenceTrimmer.trim(audio, sampleRate: rate)), 2.8, accuracy: 0.1)
    }
}
