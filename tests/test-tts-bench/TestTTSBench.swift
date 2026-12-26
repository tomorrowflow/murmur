import FluidAudio
import Foundation

// Times Kokoro the way Read Aloud uses it: one sentence per synthesize() call.
//   swift run TestTTSBench <sentences.txt> <outdir> [--voice af_heart] [--speed 1.0]
// Prints one JSON line: load time, then per sentence the synthesis time and audio length.

@main
struct TestTTSBench {
    static func main() async throws {
        var args = Array(CommandLine.arguments.dropFirst())
        guard args.count >= 2 else { print("usage: TestTTSBench <sentences.txt> <outdir> [--voice v] [--speed s]"); exit(2) }
        let sentences = try String(contentsOfFile: args.removeFirst(), encoding: .utf8)
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let out = URL(fileURLWithPath: args.removeFirst())
        var voice: String?
        var speed: Float = 1.0
        while let a = args.first {
            args.removeFirst()
            if a == "--voice" { voice = args.removeFirst() } else if a == "--speed" { speed = Float(args.removeFirst()) ?? 1 }
        }

        let t0 = Date()
        let tts = KokoroTtsManager()
        try await tts.initialize()
        if let voice { try await tts.setDefaultVoice(voice) }
        let load = Date().timeIntervalSince(t0)
        _ = try await tts.synthesize(text: "Warm up.", voiceSpeed: speed)

        var rows: [[String: Double]] = []
        for (i, s) in sentences.enumerated() {
            let t = Date()
            let wav = try await tts.synthesize(text: s, voiceSpeed: speed)
            let synth = Date().timeIntervalSince(t)
            try wav.write(to: out.appendingPathComponent("kokoro-\(i + 1).wav"))
            rows.append(["i": Double(i + 1), "synth": synth, "audio": wavSeconds(wav)])
        }
        let json: [String: Any] = ["engine": "kokoro", "load": load, "rows": rows]
        print(String(data: try JSONSerialization.data(withJSONObject: json), encoding: .utf8)!)
    }

    /// Length of a PCM WAV from its header: data chunk bytes / byte rate.
    static func wavSeconds(_ d: Data) -> Double {
        func u32(_ o: Int) -> UInt32 { d[o..<o + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } }
        let byteRate = Double(u32(28))
        var o = 12
        while o + 8 <= d.count {
            let id = String(data: d[o..<o + 4], encoding: .ascii)
            let size = Int(u32(o + 4))
            if id == "data" { return Double(size) / byteRate }
            o += 8 + size
        }
        return 0
    }
}
