import XCTest
@testable import SharedModels

final class OpenClawProgressTests: XCTestCase {
    func testStepTitlesAreShownAndEndReturnsToThinking() {
        XCTAssertEqual(OpenClawProgress.stage(stream: "item", data: ["phase": "start", "kind": "tool", "title": "Searching the web"]), "Searching the web")
        XCTAssertEqual(OpenClawProgress.stage(stream: "item", data: ["phase": "end", "title": "Searching the web"]), "Thinking")
    }

    func testHiddenAndUntitledStepsChangeNothing() {
        XCTAssertNil(OpenClawProgress.stage(stream: "item", data: ["phase": "start", "title": "x", "hideFromChannelProgress": true]))
        XCTAssertNil(OpenClawProgress.stage(stream: "item", data: ["phase": "update", "title": "  "]))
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
