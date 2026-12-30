import XCTest
import CoreAudio
@testable import SharedModels

final class MicrophoneRouteTests: XCTestCase {
    private let airPods = MicrophoneRoute.Device(id: 10, name: "AirPods", isBluetooth: true)
    private let builtIn = MicrophoneRoute.Device(id: 20, name: "MacBook Pro Microphone", isBluetooth: false)
    private let usb = MicrophoneRoute.Device(id: 30, name: "USB Mic", isBluetooth: false)

    func testBluetoothDefaultRecordsFromTheMacsMicrophone() {
        XCTAssertEqual(MicrophoneRoute.choose(selected: nil, systemDefault: airPods, builtIn: builtIn, avoidBluetooth: true), builtIn)
    }

    func testBluetoothDefaultIsKeptWhenTheSettingIsOff() {
        XCTAssertEqual(MicrophoneRoute.choose(selected: nil, systemDefault: airPods, builtIn: builtIn, avoidBluetooth: false), airPods)
    }

    func testBluetoothDefaultIsKeptOnAMacWithoutMicrophone() {
        XCTAssertEqual(MicrophoneRoute.choose(selected: nil, systemDefault: airPods, builtIn: nil, avoidBluetooth: true), airPods)
    }

    func testAPickedMicrophoneAlwaysWins() {
        XCTAssertEqual(MicrophoneRoute.choose(selected: airPods, systemDefault: usb, builtIn: builtIn, avoidBluetooth: true), airPods)
    }

    func testWiredDefaultIsUsedAsIs() {
        XCTAssertEqual(MicrophoneRoute.choose(selected: nil, systemDefault: usb, builtIn: builtIn, avoidBluetooth: true), usb)
    }
}

/// Opens the real microphone. Run with MURMUR_MIC_TESTS=1.
final class MicrophoneRecorderHardwareTests: XCTestCase {
    private func defaultInput() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return id
    }

    /// True while this process has any input running, as Core Audio sees it.
    private func thisProcessIsRecording() -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var pid = getpid()
        var process = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                         UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process) == noErr, process != 0 else { return false }
        address.mSelector = kAudioProcessPropertyIsRunningInput
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running)
        return running != 0
    }

    func testRecordsFromTheRoutedMicrophoneAndReleasesIt() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MURMUR_MIC_TESTS"] == "1", "set MURMUR_MIC_TESTS=1")
        let before = defaultInput()
        let recorder = MicrophoneRecorder(configuration: .init(label: "hwtest", targetSampleRate: 16000))
        let ready = expectation(description: "mic ready")
        recorder.onMicReady = { ready.fulfill() }
        recorder.onStartFailure = { XCTFail($0) }
        recorder.start()
        wait(for: [ready], timeout: 5)
        XCTAssertTrue(thisProcessIsRecording())
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))

        let done = expectation(description: "stopped")
        var captured: [Float] = []
        recorder.stop { captured = $0; done.fulfill() }
        wait(for: [done], timeout: 5)

        print("captured \(captured.count) samples from \(AudioDeviceManager.shared.recordingInput()?.name ?? "?")")
        XCTAssertGreaterThan(captured.count, 12_000, "about a second at 16 kHz")
        XCTAssertEqual(defaultInput(), before, "the system default input must never change")
        XCTAssertFalse(thisProcessIsRecording(), "the microphone must be released after stop")
    }
}
