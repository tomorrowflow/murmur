import Foundation
import AVFoundation
import AudioToolbox
import CoreAudio

/// Records from one microphone: resampling to a target rate, sample accumulation and level
/// metering.
///
/// Capture runs on a Core Audio input unit (AUHAL) bound to the device `MicrophoneRoute`
/// picks. Unlike `AVAudioEngine`, whose input node binds to the system default input (and
/// shares its unit with the default output) the moment it is touched, this opens nothing but
/// the chosen microphone: with AirPods connected and the Mac's microphone chosen, the AirPods
/// never leave their playback profile. The system default devices are never changed, and the
/// unit is disposed at the end of every session, so Murmur holds no audio device while idle.
///
/// Engine work runs on a private serial queue (opening a Bluetooth mic can block for 1–2 s),
/// so a `stop()` issued while a `start()` is in flight is applied after that start completes.
///
/// Threading contract: `start`, `stop`, `cancel` and `clearBuffer` are called on the main
/// thread, and every callback except `onSamples` is delivered on the main thread.
public final class MicrophoneRecorder {

    public struct Configuration {
        /// Prefix for log lines and dispatch queue labels.
        public var label: String
        /// Rate the captured audio is resampled to before it reaches the buffer.
        public var targetSampleRate: Double

        public init(label: String, targetSampleRate: Double = 16000) {
            self.label = label
            self.targetSampleRate = targetSampleRate
        }
    }

    // MARK: - Callbacks

    /// Fires once per session, when the first audio buffer arrives: the mic is really live.
    public var onMicReady: (() -> Void)?
    /// Input level in dBFS, about 20 times a second.
    public var onLevel: ((Float) -> Void)?
    /// Each chunk of resampled samples as it arrives, off the main thread. Used for live preview.
    public var onSamples: (([Float]) -> Void)?
    /// The buffer grew past `maxBufferSamples`. The owner decides what to do (normally stop).
    public var onBufferLimit: (() -> Void)?
    /// The microphone refused to open. The session is already torn down.
    public var onStartFailure: ((String) -> Void)?
    /// The microphone went away mid-session. Already torn down.
    public var onEngineLost: ((String) -> Void)?

    // MARK: - State (main thread only)

    public private(set) var isRecording = false
    /// True between `start()` and the microphone actually running. A second `start()` is
    /// ignored while this holds; a `stop()` is honoured and applied once the start completes.
    public private(set) var isStarting = false

    // MARK: - Internals

    private let config: Configuration
    private let engineQueue: DispatchQueue
    /// Owns the sample buffer and all per-chunk processing, in arrival order.
    private let bufferQueue: DispatchQueue

    /// engineQueue-confined.
    private var unit: HALInputUnit?
    private var device: MicrophoneRoute.Device?
    private var deviceListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var engineStartAttempts = 0

    /// bufferQueue-confined.
    private var audioBuffer: [Float] = []
    private var autoStopRequested = false
    private var activeMaxBufferSamples = Int.max
    private var micReadyFired = false
    private var resampler: StreamingResampler?
    private var lastLevelPublish: TimeInterval = 0
    private static let levelPublishInterval: TimeInterval = 1.0 / 20.0

    /// Identifies the current capture session. Bumped by every start, stop and cancel, so
    /// work queued for a session the caller has already abandoned drops out instead of
    /// bringing up a microphone nobody is listening to.
    private var activeSession = 0
    private let sessionLock = NSLock()

    private func beginSession() -> Int {
        sessionLock.lock(); defer { sessionLock.unlock() }
        activeSession &+= 1
        return activeSession
    }

    private func endSession() {
        sessionLock.lock(); defer { sessionLock.unlock() }
        activeSession &+= 1
    }

    private func isCurrent(_ session: Int) -> Bool {
        sessionLock.lock(); defer { sessionLock.unlock() }
        return activeSession == session
    }

    public init(configuration: Configuration) {
        self.config = configuration
        self.engineQueue = DispatchQueue(label: "com.murmur.\(configuration.label).engine")
        self.bufferQueue = DispatchQueue(label: "com.murmur.\(configuration.label).audioBuffer")
    }

    // MARK: - Lifecycle

    /// Begin capturing. `isRecording` flips synchronously (callers gate UI and stop-handling
    /// on it) while the microphone comes up on a background queue.
    ///
    /// - Parameters:
    ///   - maxBufferSamples: buffer ceiling before `onBufferLimit` fires.
    ///   - gate: optional async precondition. It receives a `launch` closure and must call it
    ///     once the microphone may open (used to let a media-pause snapshot resolve first).
    ///     A `stop()` during the gate cancels the launch rather than orphaning a live mic.
    public func start(maxBufferSamples: Int = .max, gate: ((@escaping () -> Void) -> Void)? = nil) {
        guard !isStarting, !isRecording else { return }
        isStarting = true
        isRecording = true
        let session = beginSession()

        bufferQueue.sync {
            audioBuffer.removeAll()
            autoStopRequested = false
            activeMaxBufferSamples = maxBufferSamples
            micReadyFired = false
            resampler = StreamingResampler(targetSampleRate: config.targetSampleRate)
        }

        let launch: () -> Void = { [weak self] in
            self?.engineQueue.async {
                guard let self = self, self.isCurrent(session) else { return }
                self.open(session: session)
            }
        }
        if let gate = gate { gate(launch) } else { launch() }
    }

    /// Stop capturing and hand the captured samples back on the main thread.
    /// Safe to call while a start is still in flight: the teardown queues behind it.
    public func stop(deliveringSamples completion: @escaping ([Float]) -> Void) {
        guard isRecording else { return }
        isRecording = false
        isStarting = false
        endSession()

        engineQueue.async { [weak self] in
            guard let self = self else { return }
            self.close()
            // Chunks already handed to the buffer queue are processed before this snapshot.
            let samples = self.bufferQueue.sync { self.audioBuffer }
            DispatchQueue.main.async { completion(samples) }
        }
    }

    /// Stop capturing and discard whatever was captured.
    public func cancel() {
        guard isRecording else { return }
        isRecording = false
        isStarting = false
        endSession()

        engineQueue.async { [weak self] in
            guard let self = self else { return }
            self.close()
            self.bufferQueue.sync { self.audioBuffer.removeAll() }
        }
    }

    /// Discard audio captured so far without stopping, e.g. what a Bluetooth mic emits
    /// before its profile switch settles.
    public func clearBuffer() {
        bufferQueue.sync { audioBuffer.removeAll() }
    }

    /// Test hook: how many times a session actually tried to open the microphone.
    internal func engineStartAttemptsForTesting() -> Int {
        engineQueue.sync { engineStartAttempts }
    }

    // MARK: - Microphone (engineQueue only)

    private func open(session: Int) {
        engineStartAttempts += 1
        guard let device = AudioDeviceManager.shared.recordingInput() else {
            fail(session, start: true, "No microphone is connected.")
            return
        }
        self.device = device
        do {
            try openUnit(on: device)
            listen(to: device.id, session: session)
            print("🎤 \(config.label): recording from \(device.name)\(device.isBluetooth ? " (Bluetooth)" : "") at \(Int(unit?.sampleRate ?? 0)) Hz")
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.isCurrent(session) else { return }
                self.isStarting = false
            }
        } catch {
            print("\(config.label): could not open \(device.name): \(error.localizedDescription)")
            close()
            fail(session, start: true, "Could not start the microphone (\(device.name)): \(error.localizedDescription)")
        }
    }

    private func openUnit(on device: MicrophoneRoute.Device) throws {
        let newUnit = HALInputUnit(deviceID: device.id) { [weak self] frames, rate in
            self?.receive(frames, sampleRate: rate)
        }
        try newUnit.open()
        unit = newUnit
        try newUnit.start()
    }

    /// Releases the microphone completely. Idempotent.
    private func close() {
        removeDeviceListeners()
        unit?.dispose()
        unit = nil
        device = nil
    }

    /// Reports a failure for `session` unless the caller has already moved on, so a late
    /// report never flips the flags of a newer recording.
    private func fail(_ session: Int, start: Bool, _ message: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isCurrent(session) else { return }
            self.isRecording = false
            self.isStarting = false
            if start { self.onStartFailure?(message) } else { self.onEngineLost?(message) }
        }
    }

    // MARK: - Device changes

    /// Follows the open device: a disconnect ends the session, a sample-rate change (another
    /// app reconfiguring it) reopens the unit at the new rate and keeps the samples so far.
    private func listen(to deviceID: AudioDeviceID, session: Int) {
        for selector in [kAudioDevicePropertyDeviceIsAlive, kAudioDevicePropertyNominalSampleRate] {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.deviceChanged(selector, session: session)
            }
            if AudioObjectAddPropertyListenerBlock(deviceID, &address, engineQueue, block) == noErr {
                deviceListeners.append((address, block))
            }
        }
    }

    private func removeDeviceListeners() {
        guard let id = device?.id else { deviceListeners.removeAll(); return }
        for (address, block) in deviceListeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(id, &address, engineQueue, block)
        }
        deviceListeners.removeAll()
    }

    private func deviceChanged(_ selector: AudioObjectPropertySelector, session: Int) {
        guard isCurrent(session), let device = device else { return }
        if selector == kAudioDevicePropertyDeviceIsAlive {
            print("⚠️ \(config.label): \(device.name) disconnected")
            close()
            fail(session, start: false, "The microphone (\(device.name)) was disconnected.")
            return
        }
        print("🔁 \(config.label): \(device.name) changed its sample rate — reopening")
        unit?.dispose()
        unit = nil
        do {
            try openUnit(on: device)
        } catch {
            close()
            fail(session, start: false, "The microphone (\(device.name)) stopped: \(error.localizedDescription)")
        }
    }

    // MARK: - Samples

    /// Called on the audio I/O thread with a chunk at the device rate. Copies it and does the
    /// rest (resampling, buffering, metering) on the buffer queue, off the real-time thread.
    private func receive(_ frames: UnsafeBufferPointer<Float>, sampleRate: Double) {
        let chunk = Array(frames)
        bufferQueue.async { [weak self] in self?.process(chunk, sampleRate: sampleRate) }
    }

    /// bufferQueue only.
    private func process(_ chunk: [Float], sampleRate: Double) {
        guard !chunk.isEmpty else { return }
        if !micReadyFired {
            micReadyFired = true
            DispatchQueue.main.async { [weak self] in self?.onMicReady?() }
        }

        let samples: [Float]
        if sampleRate == config.targetSampleRate {
            samples = chunk
        } else if let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk.count)),
                  let resampler = resampler {
            buffer.frameLength = AVAudioFrameCount(chunk.count)
            chunk.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: chunk.count) }
            samples = resampler.resample(buffer)
        } else {
            return
        }

        onSamples?(samples)
        audioBuffer.append(contentsOf: samples)
        if audioBuffer.count > activeMaxBufferSamples && !autoStopRequested {
            autoStopRequested = true
            print("⚠️ \(config.label): buffer limit reached")
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.isRecording else { return }
                self.onBufferLimit?()
            }
        }

        let now = ProcessInfo.processInfo.systemUptime
        if now - lastLevelPublish >= Self.levelPublishInterval {
            lastLevelPublish = now
            var sum: Float = 0
            for s in chunk { sum += s * s }
            let db = 20 * log10(max(sqrt(sum / Float(chunk.count)), 0.00001))
            DispatchQueue.main.async { [weak self] in self?.onLevel?(db) }
        }
    }
}

// MARK: - Core Audio input unit

/// One AUHAL capturing mono Float32 from one device at the device's own rate, with output
/// disabled so no output device is touched. Created per session; `dispose()` releases it.
final class HALInputUnit {
    struct Failure: LocalizedError {
        let step: String
        let status: OSStatus
        var errorDescription: String? { "\(step) failed (\(status))" }
    }

    private(set) var sampleRate: Double = 0
    private let deviceID: AudioDeviceID
    private let onFrames: (UnsafeBufferPointer<Float>, Double) -> Void
    private var unit: AudioUnit?
    private static let capacity = 8192
    private let renderBuffer = UnsafeMutablePointer<Float>.allocate(capacity: HALInputUnit.capacity)

    init(deviceID: AudioDeviceID, onFrames: @escaping (UnsafeBufferPointer<Float>, Double) -> Void) {
        self.deviceID = deviceID
        self.onFrames = onFrames
    }

    deinit {
        dispose()
        renderBuffer.deallocate()
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr { throw Failure(step: step, status: status) }
    }

    func open() throws {
        var description = AudioComponentDescription(componentType: kAudioUnitType_Output,
                                                    componentSubType: kAudioUnitSubType_HALOutput,
                                                    componentManufacturer: kAudioUnitManufacturer_Apple,
                                                    componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else { throw Failure(step: "find AUHAL", status: -1) }
        var newUnit: AudioUnit?
        try check(AudioComponentInstanceNew(component, &newUnit), "create unit")
        guard let unit = newUnit else { throw Failure(step: "create unit", status: -1) }
        self.unit = unit

        var on: UInt32 = 1, off: UInt32 = 0
        let u32 = UInt32(MemoryLayout<UInt32>.size)
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &on, u32), "enable input")
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &off, u32), "disable output")
        var device = deviceID
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                       &device, UInt32(MemoryLayout<AudioDeviceID>.size)), "select device")

        var hardware = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hardware, &size), "read format")
        guard hardware.mSampleRate > 0 else { throw Failure(step: "read format", status: -1) }
        sampleRate = hardware.mSampleRate

        // The input side of an AUHAL converts channels but not rate, so the client keeps the device rate.
        var client = AudioStreamBasicDescription(
            mSampleRate: hardware.mSampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &client, size), "set format")

        var maxFrames = UInt32(Self.capacity)
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, u32), "set slice size")

        var callback = AURenderCallbackStruct(inputProc: halInputCallback, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                                       &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "set input callback")
        try check(AudioUnitInitialize(unit), "initialize")
    }

    func start() throws {
        guard let unit = unit else { throw Failure(step: "start", status: -1) }
        try check(AudioOutputUnitStart(unit), "start")
    }

    /// Stops I/O (synchronously: no callback runs afterwards) and frees the unit. Idempotent.
    func dispose() {
        guard let unit = unit else { return }
        AudioOutputUnitStop(unit)
        self.unit = nil
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    /// Audio I/O thread.
    fileprivate func render(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                            _ timeStamp: UnsafePointer<AudioTimeStamp>, _ frameCount: UInt32) -> OSStatus {
        guard let unit = unit else { return noErr }
        let frames = min(Int(frameCount), Self.capacity)
        var list = AudioBufferList(mNumberBuffers: 1,
                                   mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4),
                                                         mData: UnsafeMutableRawPointer(renderBuffer)))
        let status = AudioUnitRender(unit, flags, timeStamp, 1, UInt32(frames), &list)
        if status == noErr {
            onFrames(UnsafeBufferPointer(start: renderBuffer, count: frames), sampleRate)
        }
        return status
    }
}

private func halInputCallback(_ refCon: UnsafeMutableRawPointer,
                              _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                              _ timeStamp: UnsafePointer<AudioTimeStamp>,
                              _ bus: UInt32, _ frameCount: UInt32,
                              _ data: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus {
    Unmanaged<HALInputUnit>.fromOpaque(refCon).takeUnretainedValue().render(flags, timeStamp, frameCount)
}
