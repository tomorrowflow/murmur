import CoreAudio

/// Which microphone a recording opens. Recording always binds to one concrete device and
/// never changes the system default, so other apps (and the AirPods) keep their state.
///
/// macOS has no high-quality AirPods microphone mode for third-party apps
/// (`bluetoothHighQualityRecording` is iOS-only): opening the AirPods mic switches them to
/// the headset profile, which drops playback to mono 16–24 kHz, uses a separate volume, and
/// stays that way while the mic is held. So a Bluetooth default is replaced by the Mac's own
/// microphone unless the person picked the Bluetooth mic themselves.
public struct MicrophoneRoute {
    public struct Device: Equatable {
        public let id: AudioDeviceID
        public let name: String
        public let isBluetooth: Bool

        public init(id: AudioDeviceID, name: String, isBluetooth: Bool) {
            self.id = id
            self.name = name
            self.isBluetooth = isBluetooth
        }
    }

    /// - Parameters:
    ///   - selected: the microphone picked in Settings, if any and still connected. Always wins.
    ///   - systemDefault: the system default input.
    ///   - builtIn: the Mac's own microphone, if it has one.
    ///   - avoidBluetooth: the "use the Mac's microphone while Bluetooth headphones are connected" setting.
    public static func choose(selected: Device?, systemDefault: Device?, builtIn: Device?, avoidBluetooth: Bool) -> Device? {
        if let selected { return selected }
        if let systemDefault, systemDefault.isBluetooth, avoidBluetooth, let builtIn { return builtIn }
        return systemDefault
    }
}
