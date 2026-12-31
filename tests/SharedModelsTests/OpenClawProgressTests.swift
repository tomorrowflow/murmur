import XCTest
@testable import SharedModels

final class OpenClawProgressTests: XCTestCase {
    func testStepTitlesAreShownAndEndReturnsToThinking() {
        XCTAssertEqual(OpenClawProgress.stage(stream: "item", data: ["phase": "start", "kind": "tool", "title": "Web Search"]), "Searching the web")
        XCTAssertEqual(OpenClawProgress.stage(stream: "item", data: ["phase": "start", "kind": "tool", "title": "Calendar Lookup"]), "Calendar Lookup")
        XCTAssertNil(OpenClawProgress.stage(stream: "item", data: ["phase": "end", "title": "Web Search"]))
    }

    func testHiddenAndUntitledStepsChangeNothing() {
        XCTAssertNil(OpenClawProgress.stage(stream: "item", data: ["phase": "start", "title": "x", "hideFromChannelProgress": true]))
        XCTAssertNil(OpenClawProgress.stage(stream: "item", data: ["phase": "update", "title": "  "]))
    }

    func testPlaceholderStepsAreSkipped() {
        // Seen from a 2026.12.24 gateway: "Preamble" and a bare "Tool" flashed between real steps.
        XCTAssertNil(OpenClawProgress.stage(stream: "item", data: ["phase": "start", "title": "Preamble"]))
        XCTAssertNil(OpenClawProgress.stage(stream: "item", data: ["phase": "start", "kind": "preamble", "title": "Writing"]))
        XCTAssertNil(OpenClawProgress.stage(stream: "item", data: ["phase": "start", "kind": "tool", "title": "Tool"]))
    }

    func testLifecycle() {
        XCTAssertEqual(OpenClawProgress.stage(stream: "lifecycle", data: ["phase": "start"]), "Thinking")
        XCTAssertEqual(OpenClawProgress.stage(stream: "lifecycle", data: ["phase": "waiting-approval"]), "Waiting for approval on the gateway")
        XCTAssertEqual(OpenClawProgress.stage(stream: "lifecycle", data: ["phase": "finishing"]), "Finishing the answer")
        XCTAssertNil(OpenClawProgress.stage(stream: "lifecycle", data: ["phase": "end"]))
    }

    func testAnswerTextAndUsageDoNotChangeTheStage() {
        XCTAssertNil(OpenClawProgress.stage(stream: "assistant", data: ["delta": "Hi"]))
        XCTAssertNil(OpenClawProgress.stage(stream: "usage", data: [:]))
    }

    func testLongTitlesAreShortened() {
        let title = String(repeating: "a", count: 200)
        XCTAssertEqual(OpenClawProgress.stage(stream: "item", data: ["phase": "start", "title": title])?.count, 80)
    }
}
