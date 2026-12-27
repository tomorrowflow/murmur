import AVFoundation
import FluidAudio
import Foundation
import SharedModels

// Live-transcription bake-off. Feeds one audio file through each engine in
// 100 ms buffers, paced like a live microphone, and reports when text first
// appears, how often it updates, how long the final text takes after the last
// audio, and the word error rate.
//
//   swift run TestStreamingDictation <audio> [--ref reference.txt] [--engines offline,sliding,eou160,eou320,eou1280,nemotron560,nemotron1120] [--v3] [--fast] [--quiet] [--trim]
//
// Without --ref, the offline Parakeet result is the reference, so WER then
// measures how far streaming drifts from what Murmur pastes today.

struct Options {
    var audio: URL
    var reference: String?
    var engines = ["offline", "sliding", "eou320", "nemotron560"]
    var version: AsrModelVersion = .v2
    var realtime = true
    var quiet = false
    var trim = false

    static func parse() -> Options {
        var args = Array(CommandLine.arguments.dropFirst())
        guard let first = args.first, !first.hasPrefix("--") else {
            print("usage: TestStreamingDictation <audio> [--ref file.txt] [--engines a,b] [--v3] [--fast] [--quiet] [--trim]")
            exit(2)
        }
        args.removeFirst()
        var o = Options(audio: URL(fileURLWithPath: first))
        while let a = args.first {
            args.removeFirst()
            switch a {
            case "--ref": o.reference = try? String(contentsOfFile: args.removeFirst(), encoding: .utf8)
            case "--engines": o.engines = args.removeFirst().split(separator: ",").map(String.init)
            case "--v3": o.version = .v3
            case "--fast": o.realtime = false
            case "--quiet": o.quiet = true
            case "--trim": o.trim = true
            default: print("unknown option \(a)"); exit(2)
            }
        }
        return o
    }
}

struct RunResult {
    let engine: String
    let loadSeconds: Double
    let firstTextSeconds: Double?   // wall time from first audio to first visible text
    let updates: Int
    let partialAtEnd: String        // what the user sees the moment they stop talking
    let finalizeSeconds: Double     // last audio fed → final text ready
    let finalText: String
}

let sampleRate = 16000.0
let chunk = 1600  // 100 ms

func pcmBuffer(_ samples: ArraySlice<Float>) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
    buf.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { src in
        buf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
    }
    return buf
}

/// Sleeps until `audioSeconds` of wall time have passed since `start`, like a live mic would.
func pace(_ audioSeconds: Double, since start: Date, realtime: Bool) async {
    guard realtime else { return }
    let wait = audioSeconds - Date().timeIntervalSince(start)
    if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
}

final class Timeline: @unchecked Sendable {
    private let lock = NSLock()
    private let start: Date
    private let quiet: Bool
    private(set) var first: Double?
    private(set) var updates = 0
    private(set) var latest = ""

    init(start: Date, quiet: Bool) { self.start = start; self.quiet = quiet }

    func record(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t != latest else { return }
        let now = Date().timeIntervalSince(start)
        if first == nil { first = now }
        updates += 1
        latest = t
        if !quiet { print(String(format: "  %6.2fs  %@", now, String(t.suffix(110)))) }
    }

    var snapshot: String { lock.lock(); defer { lock.unlock() }; return latest }
}

func modelsDirectory() -> URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FluidAudio/models")
}

func runOffline(_ samples: [Float], _ o: Options) async throws -> RunResult {
    let t0 = Date()
    let models = try await AsrModels.load(from: modelsDirectory(), version: o.version)
    let asr = AsrManager()
    try await asr.loadModels(models)
    let load = Date().timeIntervalSince(t0)
    // Today's behaviour: nothing is visible until the user stops, then one pass.
    let start = Date()
    await pace(Double(samples.count) / sampleRate, since: start, realtime: o.realtime)
    let fed = Date()
    let text = try await asr.transcribe(samples).text
    let finalize = Date().timeIntervalSince(fed)
    return RunResult(engine: "offline", loadSeconds: load, firstTextSeconds: Date().timeIntervalSince(start),
                     updates: 1, partialAtEnd: "", finalizeSeconds: finalize, finalText: text)
}

func runSliding(_ samples: [Float], _ o: Options) async throws -> RunResult {
    let t0 = Date()
    let models = try await AsrModels.load(from: modelsDirectory(), version: o.version)
    let mgr = SlidingWindowAsrManager(config: .streaming)
    try await mgr.start(models: models, source: .microphone)
    let load = Date().timeIntervalSince(t0)

    let start = Date()
    let timeline = Timeline(start: start, quiet: o.quiet)
    let updates = await mgr.transcriptionUpdates
    let listener = Task {
        for await _ in updates {
            let confirmed = await mgr.confirmedTranscript
            let volatile = await mgr.volatileTranscript
            timeline.record([confirmed, volatile].filter { !$0.isEmpty }.joined(separator: " "))
        }
    }
    var pos = 0
    while pos < samples.count {
        let end = min(pos + chunk, samples.count)
        await pace(Double(end) / sampleRate, since: start, realtime: o.realtime)
        await mgr.streamAudio(pcmBuffer(samples[pos..<end]))
        pos = end
    }
    let partial = timeline.snapshot
    let fed = Date()
    let text = try await mgr.finish()
    let finalize = Date().timeIntervalSince(fed)
    listener.cancel()
    await mgr.cleanup()
    return RunResult(engine: "sliding", loadSeconds: load, firstTextSeconds: timeline.first, updates: timeline.updates,
                     partialAtEnd: partial, finalizeSeconds: finalize, finalText: text)
}

func runStreaming(_ name: String, _ variant: StreamingModelVariant, _ samples: [Float], _ o: Options) async throws -> RunResult {
    let t0 = Date()
    let mgr = variant.createManager()
    try await mgr.loadModels()
    let load = Date().timeIntervalSince(t0)

    let start = Date()
    let timeline = Timeline(start: start, quiet: o.quiet)
    var pos = 0
    while pos < samples.count {
        let end = min(pos + chunk, samples.count)
        await pace(Double(end) / sampleRate, since: start, realtime: o.realtime)
        try await mgr.appendAudio(pcmBuffer(samples[pos..<end]))
        try await mgr.processBufferedAudio()
        timeline.record(await mgr.getPartialTranscript())
        pos = end
    }
    let partial = timeline.snapshot
    let fed = Date()
    let text = try await mgr.finish()
    let finalize = Date().timeIntervalSince(fed)
    await mgr.cleanup()
    return RunResult(engine: name, loadSeconds: load, firstTextSeconds: timeline.first, updates: timeline.updates,
                     partialAtEnd: partial, finalizeSeconds: finalize, finalText: text)
}

let streamingVariants: [String: StreamingModelVariant] = [
    "eou160": .parakeetEou160ms, "eou320": .parakeetEou320ms, "eou1280": .parakeetEou1280ms,
    "nemotron560": .nemotron560ms, "nemotron1120": .nemotron1120ms,
]

@main
struct TestStreamingDictation {
    static func main() async {
        let o = Options.parse()
        var samples: [Float]
        do { samples = try TranscriptionPipeline.loadMono16k(url: o.audio) } catch {
            print("Couldn't read \(o.audio.path): \(error)"); exit(1)
        }
        if o.trim {
            let before = Double(samples.count) / sampleRate
            samples = SilenceTrimmer.trim(samples, sampleRate: sampleRate)
            print(String(format: "Silence trimmed: %.1fs → %.1fs", before, Double(samples.count) / sampleRate))
        }
        let seconds = Double(samples.count) / sampleRate
        print(String(format: "Audio: %@ (%.1fs) · Parakeet %@ · %@", o.audio.lastPathComponent, seconds,
                     o.version == .v3 ? "v3" : "v2", o.realtime ? "paced like a live mic" : "as fast as possible"))

        var results: [RunResult] = []
        for name in o.engines {
            print("\n▶ \(name)")
            do {
                switch name {
                case "offline": results.append(try await runOffline(samples, o))
                case "sliding": results.append(try await runSliding(samples, o))
                default:
                    guard let v = streamingVariants[name] else { print("  unknown engine"); continue }
                    results.append(try await runStreaming(name, v, samples, o))
                }
                print("  final: \(results.last!.finalText)")
            } catch {
                print("  failed: \(error)")
            }
        }

        let reference = o.reference ?? results.first { $0.engine == "offline" }?.finalText
        print("\nReference: \(o.reference != nil ? "--ref file" : (reference != nil ? "offline Parakeet output" : "none"))")
        print("engine        load   first text  updates  final after  WER partial  WER final")
        for r in results {
            let wer: (String) -> String = { text in
                guard let reference, !(r.engine == "offline" && o.reference == nil) else { return "    –" }
                return String(format: "%5.1f%%", WordErrorRate.compute(reference: reference, hypothesis: text) * 100)
            }
            print(String(format: "%-12@ %5.1fs   %8@   %6d     %6.2fs     %@      %@",
                         r.engine, r.loadSeconds,
                         r.firstTextSeconds.map { String(format: "%.2fs", $0) } ?? "–",
                         r.updates, r.finalizeSeconds,
                         r.engine == "offline" ? "    –" : wer(r.partialAtEnd), wer(r.finalText)))
        }
        print("\nfirst text = seconds from the first audio until any text is visible (offline: after you stop).")
        print("final after = seconds from the last audio until the final text is ready (what paste waits on).")
    }
}
