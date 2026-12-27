import Foundation
import FluidAudio

/// Progress of one download, from fraction-only reports: megabytes, speed and time left are estimated from the
/// entry's size.
public struct DownloadMeter: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case downloading
        /// Compiling for the Neural Engine, or checking the files; no fraction.
        case preparing
    }

    public let totalBytes: Int64
    public private(set) var phase: Phase = .downloading
    public private(set) var fraction: Double = 0
    public private(set) var bytesPerSecond: Double = 0
    private var lastTime: Date?
    private var lastFraction: Double = 0

    public init(totalBytes: Int64) { self.totalBytes = totalBytes }

    public var doneBytes: Int64 { Int64(Double(totalBytes) * fraction) }

    public var secondsLeft: Double? {
        guard phase == .downloading, bytesPerSecond > 0, fraction > 0.02 else { return nil }
        return Double(totalBytes - doneBytes) / bytesPerSecond
    }

    /// `fraction` of the download, 0...1. Reports never move the bar backwards.
    public mutating func update(fraction newFraction: Double, now: Date = Date()) {
        // Once a model is preparing, later reports are for files already here.
        guard phase == .downloading else { return }
        let f = min(max(newFraction, fraction), 1)
        guard let last = lastTime else {
            lastTime = now
            lastFraction = f
            fraction = f
            return
        }
        fraction = f
        let dt = now.timeIntervalSince(last)
        guard dt >= 0.5 else { return }
        let rate = (f - lastFraction) * Double(totalBytes) / dt
        bytesPerSecond = bytesPerSecond == 0 ? rate : 0.7 * bytesPerSecond + 0.3 * rate
        lastTime = now
        lastFraction = f
    }

    public mutating func preparing() {
        phase = .preparing
        fraction = 1
    }

    /// FluidAudio reports downloading as 0...0.5 of its range, then compiling.
    public mutating func apply(_ progress: DownloadUtils.DownloadProgress) {
        switch progress.phase {
        case .listing: break
        case .downloading: update(fraction: progress.fractionCompleted / 0.5)
        case .compiling: preparing()
        }
    }
}
