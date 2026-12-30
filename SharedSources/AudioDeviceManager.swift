import Foundation
import AVFoundation
import CoreAudio

public struct AudioDevice: Equatable {
    public let uid: String
    public let name: String
    public let isInput: Bool
    public let isOutput: Bool
    
    public static let systemDefault = AudioDevice(
        uid: "system_default",
        name: "System Default",
        isInput: false,
        isOutput: false
    )
}

public class AudioDeviceManager: ObservableObject {
    public static let shared = AudioDeviceManager()
    
    @Published public var availableInputDevices: [AudioDevice] = []
    @Published public var availableOutputDevices: [AudioDevice] = []
    @Published public var useSystemDefaultInput: Bool = true
    @Published public var useSystemDefaultOutput: Bool = true
    @Published public var selectedInputDeviceUID: String?
    @Published public var selectedOutputDeviceUID: String?
    
    private let userDefaults = UserDefaults.standard
    private let inputDeviceKey = "AudioDeviceManager.selectedInputDevice"
    private let outputDeviceKey = "AudioDeviceManager.selectedOutputDevice"
    private let useSystemInputKey = "AudioDeviceManager.useSystemDefaultInput"
    private let useSystemOutputKey = "AudioDeviceManager.useSystemDefaultOutput"
    
    init() {
        loadPreferences()
        refreshDeviceList()
        setupNotifications()
    }

    deinit {
        if let block = listenerBlock {
            var devicesAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &devicesAddr,
                nil,
                block
            )
        }
    }
    
    private func loadPreferences() {
        useSystemDefaultInput = userDefaults.object(forKey: useSystemInputKey) as? Bool ?? true
        useSystemDefaultOutput = userDefaults.object(forKey: useSystemOutputKey) as? Bool ?? true
        selectedInputDeviceUID = userDefaults.string(forKey: inputDeviceKey)
        selectedOutputDeviceUID = userDefaults.string(forKey: outputDeviceKey)
    }
    
    public func savePreferences() {
        userDefaults.set(useSystemDefaultInput, forKey: useSystemInputKey)
        userDefaults.set(useSystemDefaultOutput, forKey: useSystemOutputKey)
        userDefaults.set(selectedInputDeviceUID, forKey: inputDeviceKey)
        userDefaults.set(selectedOutputDeviceUID, forKey: outputDeviceKey)
    }
    
    private var listenerBlock: AudioObjectPropertyListenerBlock?

    private func setupNotifications() {
        // Use CoreAudio property listener — much more reliable than AVAudioEngine
        // notifications for detecting Bluetooth / AirPods connections
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.refreshDeviceList()
            }
        }
        listenerBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddr,
            nil,
            block
        )
    }
    
    public func refreshDeviceList() {
        let allDevices = getAllAudioDevices()
        let inputs = [AudioDevice.systemDefault] + allDevices.filter { $0.isInput }
        let outputs = [AudioDevice.systemDefault] + allDevices.filter { $0.isOutput }
        availableInputDevices = inputs
        availableOutputDevices = outputs
        snapshotLock.lock()
        inputDeviceSnapshot = inputs
        outputDeviceSnapshot = outputs
        deviceIDByUID.removeAll()
        isBluetoothByDeviceID.removeAll()
        snapshotLock.unlock()

        // Fall back to system default if selected device was removed
        if !useSystemDefaultInput,
           let uid = selectedInputDeviceUID,
           !allDevices.contains(where: { $0.uid == uid && $0.isInput }) {
            useSystemDefaultInput = true
            savePreferences()
        }
        if !useSystemDefaultOutput,
           let uid = selectedOutputDeviceUID,
           !allDevices.contains(where: { $0.uid == uid && $0.isOutput }) {
            useSystemDefaultOutput = true
            savePreferences()
        }
    }
    
    private func getAllAudioDevices() -> [AudioDevice] {
        var devices: [AudioDevice] = []
        
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        var dataSize: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize
        )
        
        guard status == noErr else { return devices }
        
        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var audioDevices = [AudioDeviceID](repeating: 0, count: deviceCount)
        
        status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &audioDevices
        )
        
        guard status == noErr else { return devices }
        
        for deviceID in audioDevices {
            if let device = getDeviceInfo(deviceID: deviceID) {
                devices.append(device)
            }
        }
        
        return devices
    }
    
    private func getDeviceInfo(deviceID: AudioDeviceID) -> AudioDevice? {
        let uid = getDeviceUID(deviceID: deviceID) ?? ""
        let name = getDeviceName(deviceID: deviceID) ?? "Unknown Device"
        let isInput = hasInputChannels(deviceID: deviceID)
        let isOutput = hasOutputChannels(deviceID: deviceID)

        guard !uid.isEmpty && (isInput || isOutput) else { return nil }

        // Filter out virtual aggregate devices (e.g. CADefaultDeviceAggregate)
        // that macOS creates internally — they don't appear in System Settings
        let transport = getTransportType(deviceID: deviceID)
        if transport == kAudioDeviceTransportTypeAggregate {
            return nil
        }

        return AudioDevice(uid: uid, name: name, isInput: isInput, isOutput: isOutput)
    }

    private func getTransportType(deviceID: AudioDeviceID) -> UInt32 {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transportType: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(
            deviceID, &propertyAddress, 0, nil, &dataSize, &transportType
        )
        guard status == noErr else { return 0 }
        return transportType
    }
    
    private func getDeviceUID(deviceID: AudioDeviceID) -> String? {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        var dataSize: UInt32 = UInt32(MemoryLayout<CFString>.size)
        var uid: CFString?
        
        let status = AudioObjectGetPropertyData(
            deviceID,
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &uid
        )
        
        guard status == noErr, let uid = uid else { return nil }
        return uid as String
    }
    
    private func getDeviceName(deviceID: AudioDeviceID) -> String? {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        var dataSize: UInt32 = UInt32(MemoryLayout<CFString>.size)
        var name: CFString?
        
        let status = AudioObjectGetPropertyData(
            deviceID,
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &name
        )
        
        guard status == noErr, let name = name else { return nil }
        return name as String
    }
    
    private func hasInputChannels(deviceID: AudioDeviceID) -> Bool {
        hasChannels(deviceID: deviceID, scope: kAudioDevicePropertyScopeInput)
    }

    private func hasOutputChannels(deviceID: AudioDeviceID) -> Bool {
        hasChannels(deviceID: deviceID, scope: kAudioDevicePropertyScopeOutput)
    }

    private func hasChannels(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(
            deviceID,
            &propertyAddress,
            0,
            nil,
            &dataSize
        )

        guard status == noErr, dataSize > 0 else { return false }

        // Allocate the full property size: a stream configuration holds one
        // AudioBuffer per stream, and CoreAudio writes dataSize bytes — a
        // fixed single-AudioBufferList allocation overflows on multi-stream
        // devices (USB interfaces, aggregates).
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        let bufferList = raw.assumingMemoryBound(to: AudioBufferList.self)

        let getStatus = AudioObjectGetPropertyData(
            deviceID,
            &propertyAddress,
            0,
            nil,
            &dataSize,
            bufferList
        )

        guard getStatus == noErr else { return false }

        return UnsafeMutableAudioBufferListPointer(bufferList).contains { $0.mNumberChannels > 0 }
    }
    
    public func getCurrentInputDevice() -> AudioDevice? {
        if useSystemDefaultInput {
            return nil
        }
        
        guard let uid = selectedInputDeviceUID else { return nil }
        return inputDevicesSnapshot.first { $0.uid == uid }
    }
    
    public func getCurrentOutputDevice() -> AudioDevice? {
        if useSystemDefaultOutput {
            return nil
        }
        
        guard let uid = selectedOutputDeviceUID else { return nil }
        return outputDevicesSnapshot.first { $0.uid == uid }
    }
    
    public func getSystemDefaultInputDeviceID() -> AudioDeviceID? {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var deviceID: AudioDeviceID = 0
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &deviceID
        )

        guard status == noErr, deviceID != 0 else { return nil }
        return deviceID
    }

    public func getSystemDefaultOutputDeviceID() -> AudioDeviceID? {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var deviceID: AudioDeviceID = 0
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &deviceID
        )

        guard status == noErr, deviceID != 0 else { return nil }
        return deviceID
    }

    // MARK: - Recording input

    /// Lock-protected snapshot of the device lists for callers that are not on
    /// the main thread. The `@Published` arrays are rewritten on main by the
    /// CoreAudio property listener, so reading them from an engine queue is a
    /// data race on a Swift array.
    private let snapshotLock = NSLock()
    private var inputDeviceSnapshot: [AudioDevice] = []
    private var outputDeviceSnapshot: [AudioDevice] = []

    /// UID → device id, and device id → "is Bluetooth". Resolving a UID walks
    /// every device and issues a property query per device; that ran on the
    /// main thread for every push-to-talk tone. Both caches are dropped
    /// whenever the device list changes.
    private var deviceIDByUID: [String: AudioDeviceID] = [:]
    private var isBluetoothByDeviceID: [AudioDeviceID: Bool] = [:]

    /// Thread-safe copy of the current input device list.
    public var inputDevicesSnapshot: [AudioDevice] {
        snapshotLock.lock(); defer { snapshotLock.unlock() }
        return inputDeviceSnapshot
    }

    /// Thread-safe copy of the current output device list.
    public var outputDevicesSnapshot: [AudioDevice] {
        snapshotLock.lock(); defer { snapshotLock.unlock() }
        return outputDeviceSnapshot
    }

    /// Record from the Mac's own microphone while Bluetooth headphones are the input, so
    /// they keep playing in full quality: opening their mic switches them to the headset
    /// profile (mono, muffled) and costs 1–2 s at the start of every recording.
    public static let builtInMicWithBluetoothKey = "audio.builtInMicWithBluetooth"

    public var prefersBuiltInMicWithBluetooth: Bool {
        userDefaults.object(forKey: Self.builtInMicWithBluetoothKey) as? Bool ?? true
    }

    /// The microphone a recording opens. See `MicrophoneRoute` for the rule.
    public func recordingInput() -> MicrophoneRoute.Device? {
        func device(_ id: AudioDeviceID?) -> MicrophoneRoute.Device? {
            guard let id else { return nil }
            return MicrophoneRoute.Device(id: id, name: getDeviceName(deviceID: id) ?? "Microphone",
                                          isBluetooth: isBluetoothTransport(deviceID: id))
        }
        let selected = useSystemDefaultInput ? nil : selectedInputDeviceUID.flatMap { getAudioDeviceID(for: $0) }
        return MicrophoneRoute.choose(selected: device(selected), systemDefault: device(getSystemDefaultInputDeviceID()),
                                      builtIn: device(builtInMicrophoneID()), avoidBluetooth: prefersBuiltInMicWithBluetooth)
    }

    /// The Mac's own microphone, if it has one (a Mac mini or Mac Studio doesn't).
    func builtInMicrophoneID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return nil }
        return ids.first { getTransportType(deviceID: $0) == kAudioDeviceTransportTypeBuiltIn && hasInputChannels(deviceID: $0) }
    }

    /// Returns true if the given device uses Bluetooth transport.
    private func isBluetoothTransport(deviceID: AudioDeviceID) -> Bool {
        snapshotLock.lock()
        let cached = isBluetoothByDeviceID[deviceID]
        snapshotLock.unlock()
        if let cached = cached { return cached }

        let transport = getTransportType(deviceID: deviceID)
        let isBluetooth = transport == kAudioDeviceTransportTypeBluetooth ||
                          transport == kAudioDeviceTransportTypeBluetoothLE
        snapshotLock.lock()
        isBluetoothByDeviceID[deviceID] = isBluetooth
        snapshotLock.unlock()
        return isBluetooth
    }

    /// Returns true if the current input device uses Bluetooth transport
    /// (e.g. AirPods, Bluetooth headsets). These devices need extra warmup
    /// time before the microphone is ready to capture audio.
    public func isCurrentInputDeviceBluetooth() -> Bool {
        recordingInput()?.isBluetooth ?? false
    }

    /// Returns true if the current output device uses Bluetooth transport.
    public func isCurrentOutputDeviceBluetooth() -> Bool {
        guard let id = currentOutputDeviceID() else { return false }
        return isBluetoothTransport(deviceID: id)
    }

    private func currentOutputDeviceID() -> AudioDeviceID? {
        if !useSystemDefaultOutput, let uid = selectedOutputDeviceUID { return getAudioDeviceID(for: uid) }
        return getSystemDefaultOutputDeviceID()
    }

    /// Something is already playing on the output, so it is awake and a tone plays at once.
    /// An idle Bluetooth output needs a moment to wake before the first sound reaches the ear.
    public func isCurrentOutputRunning() -> Bool {
        guard let id = currentOutputDeviceID() else { return false }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &running) == noErr && running != 0
    }

    /// Bluetooth output, or the headphone jack with headphones plugged in: a tone played
    /// there can't reach a microphone, so recording need not wait for it to finish.
    public func isCurrentOutputHeadphones() -> Bool {
        guard let id = currentOutputDeviceID() else { return false }
        if isBluetoothTransport(deviceID: id) { return true }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource,
                                                 mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(id, &address) else { return false }
        var source: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &source) == noErr && source == 0x6864_706E  // 'hdpn'
    }

    public func getAudioDeviceID(for uid: String) -> AudioDeviceID? {
        snapshotLock.lock()
        let cached = deviceIDByUID[uid]
        snapshotLock.unlock()
        if let cached = cached { return cached }
        let resolved = resolveAudioDeviceID(for: uid)
        if let resolved = resolved {
            snapshotLock.lock()
            deviceIDByUID[uid] = resolved
            snapshotLock.unlock()
        }
        return resolved
    }

    private func resolveAudioDeviceID(for uid: String) -> AudioDeviceID? {
        // First, iterate through all devices to find matching UID
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        var dataSize: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize
        )
        
        guard status == noErr else { return nil }
        
        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var audioDevices = [AudioDeviceID](repeating: 0, count: deviceCount)
        
        status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &audioDevices
        )
        
        guard status == noErr else { return nil }
        
        // Check each device's UID
        for deviceID in audioDevices {
            if let deviceUID = getDeviceUID(deviceID: deviceID), deviceUID == uid {
                return deviceID
            }
        }
        
        return nil
    }
}