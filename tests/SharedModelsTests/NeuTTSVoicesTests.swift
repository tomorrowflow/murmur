import XCTest
@testable import SharedModels

final class NeuTTSVoicesTests: XCTestCase {
    func testParsesShippedCatalogShape() throws {
        let json = """
        {"oscar": {"language": "en", "transcript": "Bitcoin mining"},
         "jonas": {"language": "de", "transcript": "jeden, vom König"},
         "amelia": {"language": "en", "transcript": "It is part"}}
        """.data(using: .utf8)!
        let voices = try NeuTTSVoiceCatalog.parseBuiltIn(json)
        XCTAssertEqual(voices.map(\.id), ["jonas", "amelia", "oscar"], "sorted by language, then name")
        XCTAssertEqual(voices[1].name, "Amelia")
        XCTAssertEqual(voices[1].fileName, "amelia.mtv")
        XCTAssertEqual(voices[1].origin, .builtIn)
    }

    func testParsesRealCatalogIfPresent() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ThirdParty/neutts/neutts/voices/voices.json")
        guard let data = try? Data(contentsOf: url) else { throw XCTSkip("NeuTTS submodule not checked out") }
        let voices = try NeuTTSVoiceCatalog.parseBuiltIn(data)
        XCTAssertGreaterThanOrEqual(voices.count, 20)
        for v in voices {
            XCTAssertFalse(v.transcript.isEmpty, v.id)
            let mtv = url.deletingLastPathComponent().appendingPathComponent(v.fileName)
            XCTAssertTrue(FileManager.default.fileExists(atPath: mtv.path), "\(v.fileName) missing")
        }
    }

    func testCloneIdsAreUniqueAndMarked() {
        let a = NeuTTSVoice.newClone(name: "Me", language: "en", transcript: "hi")
        let b = NeuTTSVoice.newClone(name: "Me", language: "en", transcript: "hi")
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertTrue(a.id.hasPrefix("cloned-"))
        XCTAssertEqual(a.origin, .cloned)
    }

    func testWAVHeaderAndLength() {
        let wav = WAVEncoder.pcm16([0, 1, -1, 2], sampleRate: 24000)
        XCTAssertEqual(wav.count, 44 + 8)
        XCTAssertEqual(String(data: wav[0..<4], encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav[36..<40], encoding: .ascii), "data")
        let rate = wav[24..<28].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        XCTAssertEqual(rate, 24000)
        let last = wav[50..<52].withUnsafeBytes { $0.loadUnaligned(as: Int16.self) }
        XCTAssertEqual(last, Int16.max, "out-of-range samples are clamped")
    }
}
