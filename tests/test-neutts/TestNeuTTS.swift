import Foundation
import SharedModels

// End-to-end check of Murmur's NeuTTS engine: download, speak, clone, speak with the clone, delete it.
//   swift run TestNeuTTS <outdir> [clone.wav "exact transcript"]
// The Hugging Face token comes from HF_TOKEN or the file `hf auth login` writes.

@main
struct TestNeuTTS {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count >= 2 else { print("usage: TestNeuTTS <outdir> [clone.wav \"transcript\"]"); exit(2) }
        let out = URL(fileURLWithPath: args[1])
        print("telemetry URL: \"\(NeuTTSEngine.telemetryURL)\", enabled: \(NeuTTSEngine.telemetryEnabled)")

        let token = ProcessInfo.processInfo.environment["HF_TOKEN"]
            ?? (try? String(contentsOf: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".cache/huggingface/token"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = NeuTTSEngine.models(token: token)
        var t = Date()
        try await files.downloadModel()
        try await files.downloadVoiceEncoder()
        print(String(format: "models ready in %@ (%.1fs)", NeuTTSEngine.modelsFolder.path, Date().timeIntervalSince(t)))

        let voices = NeuTTSEngine.builtInVoices()
        print("built-in voices: \(voices.count) — \(voices.map(\.name).joined(separator: ", "))")
        guard let amelia = voices.first(where: { $0.id == "amelia" }) else { fatalError("no amelia") }

        let text = "Murmur now speaks with NeuTTS. It costs $5 on 3 May, and the build took 22 seconds."
        t = Date()
        let wav = try await NeuTTSEngine.shared.synthesizeWAV(text, voice: amelia)
        try wav.write(to: out.appendingPathComponent("neutts-amelia.wav"))
        print(String(format: "amelia: %d bytes in %.2fs (includes opening the model)", wav.count, Date().timeIntervalSince(t)))

        let long = String(repeating: "This sentence is here to make the text longer than one call allows. ", count: 12)
        print("pieces for \(long.count) chars: \(NeuTTSEngine.pieces(of: long).map(\.count))")

        guard args.count >= 4 else { return }
        let samples = try TranscriptionPipeline.loadMono16k(url: URL(fileURLWithPath: args[2]))
        t = Date()
        let result = try await NeuTTSEngine.shared.clone(samples: samples, sampleRate: 16000, name: "Test clone",
                                                          transcript: args[3], language: "en")
        print(String(format: "cloned in %.2fs, warnings: %@", Date().timeIntervalSince(t), result.warnings.isEmpty ? "none" : result.warnings.joined(separator: " | ")))
        print("cloned voices now: \(NeuTTSEngine.clonedVoices().map(\.name))")
        let cloneWav = try await NeuTTSEngine.shared.synthesizeWAV(text, voice: result.voice)
        try cloneWav.write(to: out.appendingPathComponent("neutts-clone.wav"))
        try await NeuTTSEngine.shared.deleteClone(result.voice)
        print("after delete: \(NeuTTSEngine.clonedVoices().map(\.name))")
    }
}
