import Foundation

/// Shortens long pauses and cuts leading/trailing silence before transcription.
/// Less audio to transcribe, and fewer made-up words on long quiet stretches.
public enum SilenceTrimmer {
    public struct Settings: Sendable {
        public var frameSeconds = 0.02
        /// Speech is anything this far above the recording's noise floor...
        public var aboveFloorDb: Float = 10
        /// ...but quieter than this always counts as silence, and louder always as speech.
        public var silenceCeilingDb: Float = -55
        public var speechFloorDb: Float = -35
        /// Audio kept on each side of speech.
        public var padSeconds = 0.25
        /// Louder stretches shorter than this (clicks, a bumped desk) don't count as speech.
        public var minSpeechSeconds = 0.08
        /// Pauses longer than this are cut down to `keepPauseSeconds`.
        public var maxPauseSeconds = 0.6
        public var keepPauseSeconds = 0.3
        public init() {}
    }

    /// The trimmed samples. Returns `samples` unchanged when no speech is found,
    /// so the caller's own silence check still decides what to skip.
    public static func trim(_ samples: [Float], sampleRate: Double, settings: Settings = .init()) -> [Float] {
        let frame = max(1, Int(settings.frameSeconds * sampleRate))
        let frameCount = samples.count / frame
        guard frameCount > 2 else { return samples }

        let levels: [Float] = (0..<frameCount).map { i in
            var sum: Float = 0
            for s in samples[(i * frame)..<((i + 1) * frame)] { sum += s * s }
            return 20 * log10(max(sqrt(sum / Float(frame)), 1e-6))
        }
        let floor = levels.sorted()[frameCount / 10]
        let threshold = min(max(floor + settings.aboveFloorDb, settings.silenceCeilingDb), settings.speechFloorDb)
        var speech = levels.map { $0 >= threshold }
        let minRun = max(1, Int((settings.minSpeechSeconds / settings.frameSeconds).rounded()))
        var start = 0
        while start < frameCount {
            guard speech[start] else { start += 1; continue }
            var end = start
            while end < frameCount && speech[end] { end += 1 }
            if end - start < minRun { for j in start..<end { speech[j] = false } }
            start = end
        }
        guard speech.contains(true) else { return samples }

        // Keep speech plus padding on both sides.
        let pad = Int((settings.padSeconds / settings.frameSeconds).rounded())
        var keep = [Bool](repeating: false, count: frameCount)
        for (i, isSpeech) in speech.enumerated() where isSpeech {
            for j in max(0, i - pad)...min(frameCount - 1, i + pad) { keep[j] = true }
        }

        // Inner pauses longer than maxPause keep keepPause of real audio (half from each edge).
        let maxPause = Int((settings.maxPauseSeconds / settings.frameSeconds).rounded())
        let half = Int((settings.keepPauseSeconds / settings.frameSeconds / 2).rounded())
        let first = keep.firstIndex(of: true)!, last = keep.lastIndex(of: true)!
        var i = first
        while i <= last {
            guard !keep[i] else { i += 1; continue }
            var end = i
            while end <= last && !keep[end] { end += 1 }
            if end - i <= maxPause {
                for j in i..<end { keep[j] = true }
            } else {
                for j in i..<(i + half) { keep[j] = true }
                for j in (end - half)..<end { keep[j] = true }
            }
            i = end
        }

        var out: [Float] = []
        out.reserveCapacity(samples.count)
        for (i, k) in keep.enumerated() where k {
            out.append(contentsOf: samples[(i * frame)..<((i + 1) * frame)])
        }
        return out
    }
}
