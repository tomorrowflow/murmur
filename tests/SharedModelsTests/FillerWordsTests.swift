import XCTest
@testable import SharedModels

final class FillerWordsTests: XCTestCase {
    private func check(_ input: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(FillerWords.remove(input), expected, file: file, line: line)
    }

    func testFillerAtSentenceStartPassesTheCapitalOn() {
        check("Um, I think we should go.", "I think we should go.")
        check("Ähm, wir sollten gehen.", "Wir sollten gehen.")
        check("That works. Uh, let's ship it.", "That works. Let's ship it.")
    }

    func testFillerBetweenCommas() {
        check("So, um, I think so.", "So, I think so.")
        check("Also, ähm, das passt.", "Also, das passt.")
    }

    func testFillerInsideASentence() {
        check("I was uh thinking about it.", "I was thinking about it.")
        check("We need, hmm, three more.", "We need, three more.")
        check("Ich habe äh keine Zeit.", "Ich habe keine Zeit.")
    }

    func testFillerBeforeThePeriodKeepsThePeriod() {
        check("I think um.", "I think.")
        check("Well, um.", "Well.")
    }

    func testStretchedForms() {
        check("Ummm, okay.", "Okay.")
        check("Hmmm, maybe uhhh tomorrow.", "Maybe tomorrow.")
        check("Mmm, yes.", "Yes.")
        check("Ähhm ja.", "Ja.")
        check("Erm, right. Ehm, no.", "Right. No.")
    }

    func testTrailingEllipsisGoesWithTheFiller() {
        check("I mean uh... yes.", "I mean yes.")
    }

    func testOnlyFillersLeavesNothing() {
        check("Um.", "")
        check("Uh, um", "")
    }

    func testMeaningfulWordsStay() {
        // German "er" (he), "mhm" (yes), "hum" and words that merely contain a filler.
        check("Er sagt, mhm, das stimmt.", "Er sagt, mhm, das stimmt.")
        check("The drum hummed, ahem, humbly.", "The drum hummed, ahem, humbly.")
        check("Summer, umbrella, Uhr, Ähre.", "Summer, umbrella, Uhr, Ähre.")
        check("I'm in room 3m.", "I'm in room 3m.")
    }
}
