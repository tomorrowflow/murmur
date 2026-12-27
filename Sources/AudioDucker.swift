import AudioToolbox
import CoreAudio
import Foundation

/// Silences the speakers while the mic records, so a movie or call playing on this Mac
/// doesn't end up in the transcript.
///
/// It mutes rather than lowering the volume: measured with Parakeet, playback at 8%, 3% and 1%
/// volume was still transcribed nearly word for word; only silence kept it out.
/// Headphones (wired or Bluetooth) can't leak into the mic, so they're left alone.
class AudioDucker {
    static let shared = AudioDucker()

    /// What was changed, on which device, so `restore` undoes exactly that, even after a crash.
    private struct Saved: Codable {
        enum Change: Codable { case mute(wasMuted: Bool), volume(Float32) }
        let deviceUID: String
        let change: Change
    }

    /// A file, not UserDefaults: defaults are written in the background and a crash right after
    /// muting would lose them, leaving the speakers muted for good.
    private static let savedFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Murmur/muted-output.json")
    private var saved: Saved?

    private init() {}

    func duck() {
        guard saved == nil, let device = Self.defaultOutputDevice(), let uid = Self.uid(of: device) else { return }
        if Self.isHeadphones(device) {
            print("AudioDucker: output is headphones — leaving it alone")
            return
        }
        let change: Saved.Change
        if Self.isSettable(device, kAudioDevicePropertyMute), let muted: UInt32 = Self.get(device, kAudioDevicePropertyMute) {
            Self.set(device, kAudioDevicePropertyMute, UInt32(1))
            change = .mute(wasMuted: muted != 0)
        } else if let volume: Float32 = Self.get(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume) {
            Self.set(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(0))
            change = .volume(volume)
        } else {
            print("AudioDucker: output has no mute or volume control — can't silence it")
            return
        }
        let record = Saved(deviceUID: uid, change: change)
        saved = record
        try? FileManager.default.createDirectory(at: Self.savedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(record).write(to: Self.savedFile, options: .atomic)
        print("AudioDucker: silenced output (\(change))")
    }

    func restore() {
        guard let record = saved else { return }
        saved = nil
        Self.undo(record)
    }

    /// A crash or force-quit mid-recording would leave the speakers muted; undo it at launch.
    func recoverAfterCrash() {
        guard saved == nil,
              let data = try? Data(contentsOf: Self.savedFile),
              let record = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        print("AudioDucker: restoring output left silenced by the previous run")
        Self.undo(record)
    }

    private static func undo(_ record: Saved) {
        try? FileManager.default.removeItem(at: savedFile)
        // The device the change was made on, which may no longer be the default output.
        guard let device = device(forUID: record.deviceUID) else { return }
        switch record.change {
        case .mute(let wasMuted): set(device, kAudioDevicePropertyMute, UInt32(wasMuted ? 1 : 0))
        case .volume(let v): set(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, v)
        }
        print("AudioDucker: restored output (\(record.change))")
    }

    // MARK: - Core Audio

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func get<T>(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput) -> T? {
        var addr = address(selector, scope)
        guard AudioObjectHasProperty(device, &addr) else { return nil }
        let value = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { value.deallocate() }
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, value) == noErr ? value.pointee : nil
    }

    private static func set<T>(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T) {
        var addr = address(selector)
        var v = value
        let status = AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<T>.size), &v)
        if status != noErr { print("AudioDucker: setting \(selector) failed: \(status)") }
    }

    private static func isSettable(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var addr = address(selector)
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &addr)
            && AudioObjectIsPropertySettable(device, &addr, &settable) == noErr && settable.boolValue
    }

    private static func defaultOutputDevice() -> AudioObjectID? {
        let id: AudioObjectID? = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
        return id.flatMap { $0 == 0 ? nil : $0 }
    }

    private static func uid(of device: AudioObjectID) -> String? {
        let uid: CFString? = get(device, kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal)
        return uid as String?
    }

    private static func device(forUID uid: String) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal)
        var cfUID = uid as CFString
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { ptr in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                       UInt32(MemoryLayout<CFString>.size), ptr, &size, &device)
        }
        return status == noErr && device != 0 ? device : nil
    }

    /// Bluetooth output (AirPods and the like), or the built-in jack with headphones plugged in.
    private static func isHeadphones(_ device: AudioObjectID) -> Bool {
        let transport: UInt32? = get(device, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal)
        if transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE { return true }
        let source: UInt32? = get(device, kAudioDevicePropertyDataSource)
        return source == 0x6864_706E  // 'hdpn'
    }
}
