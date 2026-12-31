import XCTest
@testable import SharedModels

final class OpenClawChatTextTests: XCTestCase {
    private func message(_ text: String) -> [String: Any] {
        ["role": "assistant", "content": [["type": "text", "text": text]]]
    }

    func testFirstFrameSnapshotThenAppends() {
        var text = OpenClawChatText.apply(["state": "delta", "deltaText": "Hel", "message": message("Hel")], to: "")
        XCTAssertEqual(text, "Hel", "the snapshot already contains deltaText; it must not be added twice")
        text = OpenClawChatText.apply(["state": "delta", "deltaText": "lo"], to: text)
        text = OpenClawChatText.apply(["state": "delta", "deltaText": " there"], to: text)
        XCTAssertEqual(text, "Hello there")
    }

    func testReplaceSetsTheWholeText() {
        XCTAssertEqual(OpenClawChatText.apply(["deltaText": "Fresh", "replace": true], to: "Old text"), "Fresh")
        XCTAssertEqual(OpenClawChatText.apply(["deltaText": "", "replace": true], to: "Old text"), "")
    }

    func testFinalWithoutMessageKeepsTheAssembledText() {
        XCTAssertEqual(OpenClawChatText.apply(["state": "final"], to: "Hello there"), "Hello there")
    }

    func testFinalWithMessageUsesIt() {
        XCTAssertEqual(OpenClawChatText.apply(["state": "final", "message": message("Hello there.")], to: "Hello there"), "Hello there.")
    }

    func testOlderGatewaysSendCumulativeMessages() {
        var text = OpenClawChatText.apply(["state": "delta", "message": message("One")], to: "")
        text = OpenClawChatText.apply(["state": "delta", "message": message("One two")], to: text)
        XCTAssertEqual(text, "One two")
    }

    func testNonTextBlocksAreSkipped() {
        let m: [String: Any] = ["content": [["type": "tool_use", "name": "x"], ["type": "text", "text": "Answer"]]]
        XCTAssertEqual(OpenClawChatText.text(of: m), "Answer")
    }
}
