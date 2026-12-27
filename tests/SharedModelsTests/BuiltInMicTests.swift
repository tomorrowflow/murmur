import XCTest
import CoreAudio
@testable import SharedModels

/// Hardware check: on a MacBook the built-in microphone is found among the audio devices.
final class BuiltInMicTests: XCTestCase {
    func testFindsTheMacsOwnMicrophone() throws {
        let model = ProcessInfo.processInfo.environment["MURMUR_EXPECT_BUILTIN_MIC"] ?? ""
        try XCTSkipIf(model != "1", "set MURMUR_EXPECT_BUILTIN_MIC=1 on a Mac with a built-in microphone")
        let id = try XCTUnwrap(AudioDeviceManager.shared.builtInMicrophoneID())
        XCTAssertGreaterThan(id, 0)
    }
}
