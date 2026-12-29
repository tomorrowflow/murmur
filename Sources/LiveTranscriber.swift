import AVFoundation
import FluidAudio
import SharedModels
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

    /// The encoder is what FluidAudio checks too; the folder alone appears as soon as a download starts.
    var isDownloaded: Bool {
        FileManager.default.fileExists(atPath: Self.modelFolder.appendingPathComponent("encoder/encoder_int8.mlmodelc").path)
    }

    /// Progress while the model downloads; nil otherwise.
    @Published private(set) var meter: DownloadMeter?

    /// Downloads the model without loading it into memory. Safe to call repeatedly.
    func download() async throws {
        guard !isDownloaded, meter == nil else { return }
        meter = DownloadMeter(totalBytes: ModelCatalog.nemotron.bytes)
        defer { meter = nil }
        let base = Self.modelFolder.deletingLastPathComponent().deletingLastPathComponent()
        try await DownloadUtils.downloadRepo(.nemotronStreaming560, to: base) { progress in
            Task { @MainActor in LiveTranscriber.shared.meter?.apply(progress) }
        }
        objectWillChange.send()
    }

    /// Removes the download; turns live text off first.
    func delete() {
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
        unload()
        try? FileManager.default.removeItem(at: Self.modelFolder)
        objectWillChange.send()
    }

    /// Downloads (first time) and loads the model. Safe to call repeatedly.
    func prepare() async {
        guard manager == nil, state != .loading else { return }
        state = .loading
        let mgr = StreamingModelVariant.nemotron560ms.createManager()
        do {
            try await download()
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

    /// A non-English language heard in the last session. The next session keeps its live text
    /// hidden until the check below confirms English, so German speech never flashes nonsense.
    private var lastOtherLanguage: String?

    /// Seconds of audio after which the language is checked, until one check is sure.
    nonisolated static let languageChecks: [Double] = [3, 6, 9]

    /// Starts a session. `onText` gets each new partial transcript on the main actor.
    /// Returns false when the preview is off or the model isn't loaded yet.
    ///
    /// The preview model only knows English. When Parakeet v3 is loaded, the first seconds are
    /// also transcribed with it and their language checked; for any other language the preview
    /// stops and `onText` gets a notice instead. The pasted text is unaffected either way.
    @discardableResult
    func begin(onText: @escaping @MainActor (String) -> Void) -> Bool {
        end()
        guard Self.isEnabled, let mgr = manager else { return false }
        let parakeet = ModelStateManager.shared.loadedParakeetTranscriber
        let startHidden = parakeet != nil && lastOtherLanguage != nil
        let (stream, continuation) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .unbounded)
        session.withLock { $0 = continuation }
        let before = previous
        previous = Task.detached(priority: .userInitiated) {
            await before?.value
            try? await mgr.reset()
            var shown = ""
            var hidden = startHidden
            var heard = [Float]()
            var pendingChecks = parakeet == nil ? [] : Self.languageChecks
            var stopped = false
            for await samples in stream {
                if stopped { continue }
                if let parakeet, let next = pendingChecks.first {
                    heard += samples
                    if Double(heard.count) >= next * 16000 {
                        pendingChecks.removeFirst()
                        let verdict = SpokenLanguage.verdict(for: await parakeet.multilingualTranscript(of: heard) ?? "")
                        switch verdict {
                        case .other(let code, let name):
                            print("Live text: \(name) detected — preview stopped")
                            stopped = true
                            await MainActor.run {
                                LiveTranscriber.shared.lastOtherLanguage = code
                                onText("\(name) detected. Live text only works for English, so your text appears when you stop.")
                            }
                            continue
                        case .english:
                            pendingChecks = []
                            await MainActor.run { LiveTranscriber.shared.lastOtherLanguage = nil }
                        case .unsure:
                            break
                        }
                        if hidden, verdict == .english || pendingChecks.isEmpty {
                            hidden = false
                            let text = shown
                            await MainActor.run { onText(text) }
                        }
                    }
                }
                do {
                    try await mgr.appendAudio(Self.buffer(samples))
                    try await mgr.processBufferedAudio()
                } catch { continue }
                let text = await mgr.getPartialTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
                if text != shown {
                    shown = text
                    if !hidden { await MainActor.run { onText(text) } }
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
