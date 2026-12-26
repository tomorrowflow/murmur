import AVFoundation
import FluidAudio
import Foundation
import os

/// Streams the microphone into Nemotron-560 while the user dictates, so the overlay can show
/// text as they speak. Preview only: the pasted text still comes from the normal transcription.
@MainActor
final class LiveTranscriber: ObservableObject {
    static let shared = LiveTranscriber()
    static let enabledKey = "stt.livePreview"

    enum ModelState: Equatable { case notDownloaded, loading, ready, failed(String) }

    @Published private(set) var state: ModelState = .notDownloaded
    private var manager: (any StreamingAsrManager)?
    /// Read by the recorder's audio thread, so it sits behind a lock rather than on the main actor.
    nonisolated private let session = OSAllocatedUnfairLock<AsyncStream<[Float]>.Continuation?>(initialState: nil)
    private var previous: Task<Void, Never>?

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// FluidAudio's download folder for the 560 ms variant (about 600 MB).
    static var modelFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FluidAudio/Models/nemotron-streaming/560ms")
    }

    private init() {}

    var isDownloaded: Bool { FileManager.default.fileExists(atPath: Self.modelFolder.path) }

    /// Downloads (first time) and loads the model. Safe to call repeatedly.
    func prepare() async {
        guard manager == nil, state != .loading else { return }
        state = .loading
        let mgr = StreamingModelVariant.nemotron560ms.createManager()
        do {
            try await mgr.loadModels()
            // The first chunks after loading run ~3 s slow; spend that on silence now, not on the first dictation.
            try await mgr.appendAudio(Self.buffer([Float](repeating: 0, count: 32000)))
            try await mgr.processBufferedAudio()
            try await mgr.reset()
            manager = mgr
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Frees the model's memory when the user turns the preview off.
    func unload() {
        end()
        guard let mgr = manager else { return }
        manager = nil
        state = .notDownloaded
        Task { await mgr.cleanup() }
    }

    /// Starts a session. `onText` gets each new partial transcript on the main actor.
    /// Returns false when the preview is off or the model isn't loaded yet.
    @discardableResult
    func begin(onText: @escaping @MainActor (String) -> Void) -> Bool {
        end()
        guard Self.isEnabled, let mgr = manager else { return false }
        let (stream, continuation) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .unbounded)
        session.withLock { $0 = continuation }
        let before = previous
        previous = Task.detached(priority: .userInitiated) {
            await before?.value
            try? await mgr.reset()
            var shown = ""
            for await samples in stream {
                do {
                    try await mgr.appendAudio(Self.buffer(samples))
                    try await mgr.processBufferedAudio()
                } catch { continue }
                let text = await mgr.getPartialTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
                if text != shown {
                    shown = text
                    await MainActor.run { onText(text) }
                }
            }
        }
        return true
    }

    /// 16 kHz mono samples from the recorder; callable from any thread.
    nonisolated func feed(_ samples: [Float]) {
        _ = session.withLock { $0?.yield(samples) }
    }

    /// Ends the session; the stream drains in the background.
    func end() {
        session.withLock { $0?.finish(); $0 = nil }
    }

    nonisolated private static func buffer(_ samples: [Float]) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        return buf
    }
}
