import AVFoundation
import XCTest
@testable import SharedModels

/// Runs the real Parakeet v3 model. Opt in with MURMUR_MODEL_TESTS=1 and WAV paths in
/// MURMUR_TEST_WAV_DE / MURMUR_TEST_WAV_EN (16 kHz mono float).
final class SpokenLanguageModelTests: XCTestCase {
    func testParakeetTranscriptOfGermanAndEnglishSpeech() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["MURMUR_MODEL_TESTS"] == "1", "model test")
        let parakeet = ParakeetTranscriber()
        try await parakeet.loadModel(version: .v3)
        for (key, expectGerman) in [("MURMUR_TEST_WAV_DE", true), ("MURMUR_TEST_WAV_EN", false)] {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: try XCTUnwrap(env[key])))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            let clip = Array(samples.prefix(3 * 16000))
            let text = await parakeet.multilingualTranscript(of: clip) ?? ""
            let verdict = SpokenLanguage.verdict(for: text)
            print("\(key): \(text) -> \(verdict)")
            if expectGerman {
                guard case .other(let code, _) = verdict else { return XCTFail("\(text) -> \(verdict)") }
                XCTAssertEqual(code, "de")
            } else {
                XCTAssertNotEqual(verdict, .other(code: "de", name: "German"))
            }
        }
    }
}
