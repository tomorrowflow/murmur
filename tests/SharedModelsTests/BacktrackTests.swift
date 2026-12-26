import XCTest
@testable import SharedModels

final class BacktrackTests: XCTestCase {
    func testDropsTheSentenceBeforeTheCue() {
        XCTAssertEqual(Backtrack.apply("Let's meet at three. Scratch that. Let's meet at four."), "Let's meet at four.")
    }

    func testKeepsEarlierSentences() {
        XCTAssertEqual(Backtrack.apply("Hi Anna. The report is late, scratch that, the report is ready."),
                       "Hi Anna. The report is ready.")
    }

    func testCueAtTheEndRemovesTheLastSentence() {
        XCTAssertEqual(Backtrack.apply("Ship it today. Actually no wait. Scratch that."), "Ship it today.")
    }

    func testCueAloneLeavesNothing() {
        XCTAssertEqual(Backtrack.apply("Scratch that."), "")
    }

    func testGermanCue() {
        XCTAssertEqual(Backtrack.apply("Wir treffen uns um drei. Streich das. Wir treffen uns um vier."), "Wir treffen uns um vier.")
    }

    func testSeveralCues() {
        XCTAssertEqual(Backtrack.apply("One. Two. Scratch that. Three. Scratch that. Four."), "One. Four.")
    }

    func testWordsThatOnlyContainACueAreLeftAlone() {
        let text = "Please undelete that file and rescratch thatch roofs."
        XCTAssertEqual(Backtrack.apply(text), text)
    }

    func testTextWithoutCueIsUnchanged() {
        XCTAssertEqual(Backtrack.apply("Nothing to take back here."), "Nothing to take back here.")
    }
}
