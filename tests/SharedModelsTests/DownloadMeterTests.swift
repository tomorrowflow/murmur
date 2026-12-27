import FluidAudio
import XCTest
@testable import SharedModels

final class DownloadMeterTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 0)

    func testReportsBytesSpeedAndTimeLeft() {
        var meter = DownloadMeter(totalBytes: 400_000_000)
        meter.update(fraction: 0.1, now: start)
        meter.update(fraction: 0.2, now: start.addingTimeInterval(4))  // 40 MB in 4 s
        XCTAssertEqual(meter.doneBytes, 80_000_000)
        XCTAssertEqual(meter.bytesPerSecond, 10_000_000, accuracy: 1)
        XCTAssertEqual(meter.secondsLeft ?? 0, 32, accuracy: 0.01)  // 320 MB at 10 MB/s
    }

    func testNeverMovesBackwards() {
        var meter = DownloadMeter(totalBytes: 100)
        meter.update(fraction: 0.6, now: start)
        meter.update(fraction: 0.3, now: start.addingTimeInterval(1))
        XCTAssertEqual(meter.fraction, 0.6)
    }

    func testFluidAudioDownloadIsFirstHalfThenCompiling() {
        var meter = DownloadMeter(totalBytes: 1000)
        meter.apply(.init(fractionCompleted: 0.25, phase: .downloading(completedFiles: 1, totalFiles: 4)))
        XCTAssertEqual(meter.fraction, 0.5)
        meter.apply(.init(fractionCompleted: 1, phase: .compiling(modelName: "Encoder")))
        XCTAssertEqual(meter.phase, .preparing)
        XCTAssertNil(meter.secondsLeft)
        // A later file that's already here reports downloading again; the meter stays on preparing.
        meter.apply(.init(fractionCompleted: 0.1, phase: .downloading(completedFiles: 0, totalFiles: 1)))
        XCTAssertEqual(meter.phase, .preparing)
    }

    func testParakeetFoldersMatchFluidAudio() {
        XCTAssertEqual(ParakeetVersion.v2.folder.lastPathComponent, "parakeet-tdt-0.6b-v2")
        XCTAssertEqual(ParakeetVersion.v3.folder.lastPathComponent, "parakeet-tdt-0.6b-v3")
    }
}

/// Downloads a small FluidAudio repo and checks its progress reports drive the meter. Opt in: MURMUR_NETWORK_TESTS=1.
final class DownloadMeterNetworkTests: XCTestCase {
    func testRealDownloadReportsProgress() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MURMUR_NETWORK_TESTS"] == "1", "network test")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-meter-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let meter = Locked(DownloadMeter(totalBytes: 1))
        let reports = Locked(0)
        try await DownloadUtils.downloadRepo(.vad, to: folder) { progress in
            meter.with { $0.apply(progress) }
            reports.with { $0 += 1 }
        }
        let final = meter.with { $0 }
        print("progress reports: \(reports.with { $0 }), final fraction: \(final.fraction)")
        XCTAssertGreaterThan(reports.with { $0 }, 1)
        XCTAssertEqual(final.fraction, 1, accuracy: 0.001)
    }
}

private final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ value: T) { self.value = value }
    func with<R>(_ body: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}
