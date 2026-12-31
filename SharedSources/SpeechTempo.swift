import AVFoundation

/// Speeds speech up or slows it down without changing its pitch, offline.
///
/// NeuTTS has no speaking-rate control (its pace follows the voice's reference recording),
/// so its output is time-stretched after synthesis. Runs `AVAudioUnitTimePitch` in an
/// `AVAudioEngine` in offline manual rendering mode: no audio device is opened.
public enum SpeechTempo {
    /// `samples` played `rate` times as fast (1.2 = 20 % faster). Returns the input unchanged
    /// for a rate of about 1, or if rendering fails.
    public static func stretch(_ samples: [Float], sampleRate: Int, rate: Float) -> [Float] {
        guard abs(rate - 1) > 0.01, !samples.isEmpty,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return samples }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }

        let engine = AVAudioEngine()
        let chunk: AVAudioFrameCount = 4096
        do {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: chunk)
        } catch {
            return samples
        }
        let player = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        timePitch.rate = rate
        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        do { try engine.start() } catch { return samples }
        defer { engine.stop() }

        player.scheduleBuffer(input, at: nil)
        player.play()

        let expected = Int((Double(samples.count) / Double(rate)).rounded())
        guard let out = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: chunk) else { return samples }
        var result: [Float] = []
        result.reserveCapacity(expected)
        while result.count < expected {
            let frames = min(chunk, AVAudioFrameCount(expected - result.count))
            guard (try? engine.renderOffline(frames, to: out)) == .success, let data = out.floatChannelData?[0] else { break }
            result.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
        }
        return result.count > expected / 2 ? result : samples
    }
}
