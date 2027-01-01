import AVFoundation
import SharedModels

/// Plays one podcast part while it is still arriving. Samples are scheduled on an
/// AVAudioPlayerNode as they come in; when the queue runs dry the node pauses and
/// waits for `PodcastStreamedPart.playThreshold` seconds more (or the part's end).
/// All methods and callbacks run on the main thread.
final class PodcastStreamPlayer {
    /// Playback stopped because no audio was queued.
    var onStall: (() -> Void)?
    /// Playback went on after a stall.
    var onResume: (() -> Void)?
    /// Every sample of the complete part was played.
    var onFinish: (() -> Void)?
    /// The part as received so far, to queue it again after an output device change.
    var currentPart: (() -> PodcastStreamedPart?)?

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private let leadIn: AVAudioFrameCount
    /// Samples of the part handed to the node so far.
    private var scheduledFrames = 0
    /// Samples of the part whose buffers finished playing.
    private var playedFrames = 0
    /// Part frame at which the node's current run began (its sample time 0), minus the lead-in.
    private var baseFrame = 0
    private var pendingBuffers = 0
    /// Bumped on each reschedule so callbacks of flushed buffers are ignored.
    private var generation = 0
    private var partComplete = false
    private var configObserver: NSObjectProtocol?

    private(set) var isPausedByUser = false
    private(set) var isStalled = false
    private(set) var isFinished = false

    /// True while audio is coming out of the speakers.
    var isPlaying: Bool { !isPausedByUser && !isStalled && !isFinished }

    /// - Parameter leadIn: silence played first so a Bluetooth output wakes up before speech.
    init(sampleRate: Double, leadIn: TimeInterval) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            throw NSError(domain: "PodcastStreamPlayer", code: 1)
        }
        self.format = format
        self.leadIn = AVAudioFrameCount(sampleRate * leadIn)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try engine.start()
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.restartAfterDeviceChange()
        }
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        engine.stop()
    }

    /// Seconds of the part played so far.
    var currentTime: TimeInterval {
        var frame = baseFrame
        if let renderTime = node.lastRenderTime, let playerTime = node.playerTime(forNodeTime: renderTime) {
            frame += Int(playerTime.sampleTime)
        }
        return Double(min(max(frame, playedFrames), scheduledFrames)) / format.sampleRate
    }

    /// Starts playback with what `part` holds. The caller checks `part.canPlay` first.
    func start(with part: PodcastStreamedPart) {
        baseFrame = -Int(leadIn)
        if leadIn > 0, let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: leadIn) {
            silence.frameLength = leadIn
            node.scheduleBuffer(silence, completionHandler: nil)
        }
        schedule(part)
        partComplete = part.isComplete
        node.play()
    }

    /// Hands over samples that arrived since the last call, and resumes after a stall
    /// once enough is queued.
    func update(with part: PodcastStreamedPart) {
        guard !isFinished else { return }
        partComplete = part.isComplete
        if isStalled {
            let queued = Double(part.samples.count - scheduledFrames) / format.sampleRate
            guard part.canPlay(queued: queued) else { return }
            schedule(part)
            isStalled = false
            if pendingBuffers == 0 {
                finish()
                return
            }
            if !isPausedByUser { node.play() }
            onResume?()
        } else {
            schedule(part)
            if pendingBuffers == 0 && partComplete { finish() }
        }
    }

    func pause() {
        isPausedByUser = true
        node.pause()
    }

    func resume() {
        isPausedByUser = false
        if !isStalled && !isFinished { node.play() }
    }

    func stop() {
        generation += 1
        node.stop()
        engine.stop()
        isFinished = true
    }

    // MARK: - Scheduling

    /// Half-second buffers keep a reschedule after a device change from repeating much.
    private static let bufferSeconds = 0.5

    private func schedule(_ part: PodcastStreamedPart) {
        let samples = part.samples
        let maxFrames = Int(format.sampleRate * Self.bufferSeconds)
        while scheduledFrames < samples.count {
            let end = min(scheduledFrames + maxFrames, samples.count)
            scheduleBuffer(samples[scheduledFrames..<end], endingAt: end)
            scheduledFrames = end
        }
    }

    private func scheduleBuffer(_ samples: ArraySlice<Int16>, endingAt endFrame: Int) {
        let count = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = count
        for (i, sample) in samples.enumerated() {
            channel[i] = Float(sample) / 32768
        }
        pendingBuffers += 1
        let generation = self.generation
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                self?.bufferPlayed(endingAt: endFrame, generation: generation)
            }
        }
    }

    private func bufferPlayed(endingAt endFrame: Int, generation: Int) {
        guard generation == self.generation, !isFinished else { return }
        pendingBuffers -= 1
        playedFrames = max(playedFrames, endFrame)
        guard pendingBuffers == 0 else { return }
        if partComplete {
            finish()
        } else {
            // Pause so the node's clock stops with the audio and the position stays right.
            node.pause()
            isStalled = true
            onStall?()
        }
    }

    private func finish() {
        isFinished = true
        node.stop()
        engine.stop()
        onFinish?()
    }

    /// A new output device stops the engine and drops the queued buffers: queue the part
    /// again from the end of the last buffer that finished playing.
    private func restartAfterDeviceChange() {
        guard !isFinished, let part = currentPart?() else { return }
        NSLog("Podcast: output device changed — restarting streamed playback at sample \(playedFrames)")
        generation += 1
        node.stop()
        pendingBuffers = 0
        baseFrame = playedFrames
        scheduledFrames = playedFrames
        do {
            try engine.start()
        } catch {
            NSLog("Podcast: streamed playback could not restart: \(error)")
            return
        }
        schedule(part)
        partComplete = part.isComplete
        if pendingBuffers == 0 {
            if partComplete {
                finish()
            } else if !isStalled {
                isStalled = true
                onStall?()
            }
        } else {
            isStalled = false
            if !isPausedByUser { node.play() }
        }
    }
}
