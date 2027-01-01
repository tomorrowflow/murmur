import Foundation

/// One podcast part's audio as podcastd streams it (`AUDIO_START`, `AUDIO_DATA`, `AUDIO_END`,
/// docs/PODCAST_SPEC.md §3.2.2): mono int16 samples in arrival order.
public struct PodcastStreamedPart {
    /// Playback starts, and resumes after the buffer ran dry, once this much audio is queued.
    public static let playThreshold: TimeInterval = 1.0

    public let sampleRate: Double
    public private(set) var samples: [Int16] = []
    public private(set) var isComplete = false
    /// Samples received since the part was last generated from its beginning.
    private var receivedThisPass = 0

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
    }

    public var duration: TimeInterval { Double(samples.count) / sampleRate }

    /// Adds one `AUDIO_DATA` piece and returns how many new samples it added. `seq` 0 means the
    /// server generates the part again from its beginning (after a reconnect or a re-request).
    /// The seed is fixed, so the audio is the same: samples already held are skipped.
    @discardableResult
    public mutating func append(seq: Int, pcm: [Int16]) -> Int {
        if seq == 0 {
            receivedThisPass = 0
            isComplete = false
        }
        let repeated = min(pcm.count, max(0, samples.count - receivedThisPass))
        receivedThisPass += pcm.count
        samples.append(contentsOf: pcm.dropFirst(repeated))
        return pcm.count - repeated
    }

    public mutating func finish() {
        isComplete = true
    }

    /// True when playback may start or resume with `queued` seconds not yet played.
    public func canPlay(queued: TimeInterval) -> Bool {
        isComplete || queued >= Self.playThreshold
    }

    /// Decodes an `AUDIO_DATA` `pcm` field: base64 of int16 little-endian samples.
    public static func decodePCM(base64: String) -> [Int16]? {
        guard let data = Data(base64Encoded: base64), data.count % 2 == 0 else { return nil }
        return data.withUnsafeBytes { raw in
            (0..<data.count / 2).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
    }

    /// The samples held so far as a 16-bit mono WAV file.
    public func wavData() -> Data {
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36) + byteCount)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); put(UInt32(16))
        put(UInt16(1)); put(UInt16(1))                          // PCM, mono
        put(UInt32(sampleRate)); put(UInt32(sampleRate) * 2)    // sample rate, byte rate
        put(UInt16(2)); put(UInt16(16))                         // block align, bits per sample
        data.append(contentsOf: Array("data".utf8)); put(byteCount)
        samples.map(\.littleEndian).withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}

/// When each sentence of a podcast part is spoken (PODCAST_SPEC §3.2.3).
///
/// podcastd sends the exact start of each speaker turn. A line without a start continues the
/// turn before it. Within a turn the sentences are spread by character count up to the next
/// turn's start, or to the end of the part. When no line has a start (ComfyUI without the
/// streaming node, or a replay of several parts), the starts are estimated from the text.
public struct PodcastTimeline: Equatable {
    public struct Line: Equatable {
        public var speaker: String
        public var sentences: [String]
        /// Seconds from the start of the part; nil when the line continues the previous turn.
        public var start: TimeInterval?

        public init(speaker: String, sentences: [String], start: TimeInterval?) {
            self.speaker = speaker
            self.sentences = sentences
            self.start = start
        }
    }

    public struct Sentence: Equatable {
        public let line: Int
        /// Index within its line.
        public let index: Int
        public let start: TimeInterval
    }

    public let sentences: [Sentence]
    /// Line index → the last line of the turn it belongs to.
    private let turnEnds: [Int]

    /// About 15 characters are spoken per second, for ends that aren't known yet.
    static let charsPerSecond = 15.0
    /// The gap at a change of speaker, in the estimate.
    static let speakerChangePause: TimeInterval = 0.35

    /// - Parameter duration: the part's length; nil while it is still arriving.
    public init(lines: [Line], duration: TimeInterval?) {
        let lines = lines.map { line -> Line in
            var line = line
            if line.sentences.isEmpty { line.sentences = [""] }
            return line
        }
        guard !lines.isEmpty else {
            sentences = []
            turnEnds = []
            return
        }
        var starts = lines.map(\.start)
        if starts.allSatisfy({ $0 == nil }) {
            starts = Self.estimatedStarts(lines, duration: duration)
        }
        if starts[0] == nil { starts[0] = 0 }

        // Turns: a line with a start begins one; the lines after it without one belong to it.
        var turns: [Range<Int>] = []
        for i in lines.indices where starts[i] != nil {
            if let last = turns.last { turns[turns.count - 1] = last.lowerBound..<i }
            turns.append(i..<lines.count)
        }
        var ends = Array(repeating: 0, count: lines.count)
        var result: [Sentence] = []
        for (t, turn) in turns.enumerated() {
            let begin = starts[turn.lowerBound]!
            let chars = turn.flatMap { lines[$0].sentences }.map { Double(max($0.count, 1)) }
            let total = chars.reduce(0, +)
            let end: TimeInterval
            if t + 1 < turns.count {
                end = starts[turns[t + 1].lowerBound]!
            } else if let duration, duration > begin {
                end = duration
            } else {
                end = begin + total / Self.charsPerSecond
            }
            var spoken = 0.0
            for i in turn {
                ends[i] = turn.upperBound - 1
                for (k, sentence) in lines[i].sentences.enumerated() {
                    result.append(Sentence(line: i, index: k, start: begin + (end - begin) * spoken / total))
                    spoken += Double(max(sentence.count, 1))
                }
            }
        }
        sentences = result
        turnEnds = ends
    }

    /// The sentence being spoken at `position` seconds into the part.
    public func sentence(at position: TimeInterval) -> Sentence? {
        sentences.last { $0.start <= position } ?? sentences.first
    }

    /// The last line of the turn `line` belongs to: what a listener has heard of when stopped in it.
    public func lastLineOfTurn(containing line: Int) -> Int {
        turnEnds.indices.contains(line) ? turnEnds[line] : line
    }

    /// How long the lines take to speak, for a part whose length is not known yet.
    public static func estimatedDuration(_ lines: [Line]) -> TimeInterval {
        weights(lines).reduce(0, +) / charsPerSecond
    }

    /// Starts from character counts, with a pause at each change of speaker.
    private static func estimatedStarts(_ lines: [Line], duration: TimeInterval?) -> [TimeInterval?] {
        let weights = self.weights(lines)
        let total = weights.reduce(0, +)
        let length = duration ?? total / charsPerSecond
        var elapsed = 0.0
        return weights.map { weight in
            defer { elapsed += weight }
            return total > 0 ? length * elapsed / total : 0
        }
    }

    private static func weights(_ lines: [Line]) -> [Double] {
        lines.indices.map { i in
            var weight = Double(max(lines[i].sentences.joined(separator: " ").count, 10))
            if i > 0 && lines[i].speaker != lines[i - 1].speaker {
                weight += speakerChangePause * charsPerSecond
            }
            return weight
        }
    }
}
