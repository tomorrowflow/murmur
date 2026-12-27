import XCTest
@testable import SharedModels

final class PersonalDictionaryTests: XCTestCase {
    let words = [
        DictionaryEntry(kind: .word, spoken: "cloud code", written: "Claude Code"),
        DictionaryEntry(kind: .word, spoken: "parakeet", written: "Parakeet"),
    ]
    let snippets = [
        DictionaryEntry(kind: .snippet, spoken: "my calendar link", written: "https://cal.example.com/me"),
    ]

    func testWordsReplaceWholePhrasesInAnyCase() {
        XCTAssertEqual(PersonalDictionary.applyWords("I asked Cloud Code about parakeets and parakeet.", entries: words),
                       "I asked Claude Code about parakeets and Parakeet.")
    }

    func testWordsMatchAcrossHyphensTheModelInserted() {
        XCTAssertEqual(PersonalDictionary.applyWords("cloud-code works", entries: words), "Claude Code works")
    }

    func testSnippetAloneBecomesTheText() {
        XCTAssertEqual(PersonalDictionary.applySnippets("My calendar link.", entries: snippets), "https://cal.example.com/me")
    }

    func testSnippetInsideASentence() {
        XCTAssertEqual(PersonalDictionary.applySnippets("Book a slot here: my calendar link, thanks.", entries: snippets),
                       "Book a slot here: https://cal.example.com/me, thanks.")
    }

    func testReplacementTextIsLiteral() {
        let e = [DictionaryEntry(kind: .snippet, spoken: "price", written: "$10 \\1")]
        XCTAssertEqual(PersonalDictionary.applySnippets("The price is fine", entries: e), "The $10 \\1 is fine")
    }

    // MARK: corrections

    func testFindsARespelledWordInsideALargerField() {
        let field = "Earlier notes.\nI asked Claude to review the pull request before lunch.\nMore text after."
        XCTAssertEqual(CorrectionFinder.corrections(pasted: "I asked Cloud to review the pull request before lunch.", field: field),
                       [.init(from: "Cloud", to: "Claude")])
    }

    func testFindsAMultiWordCorrection() {
        XCTAssertEqual(CorrectionFinder.corrections(pasted: "open cloud code and run the tests", field: "open Claude Code and run the tests"),
                       [.init(from: "cloud code", to: "Claude Code")])
    }

    func testFindsMeaningfulCapitals() {
        XCTAssertEqual(CorrectionFinder.corrections(pasted: "push it to github today", field: "push it to GitHub today"),
                       [.init(from: "github", to: "GitHub")])
    }

    func testIgnoresSentenceCaseAndUntouchedText() {
        XCTAssertEqual(CorrectionFinder.corrections(pasted: "thanks for the update", field: "Thanks for the update."), [])
    }

    func testIgnoresRewordingThatIsNotARespelling() {
        XCTAssertEqual(CorrectionFinder.corrections(pasted: "let's have a meeting on Friday", field: "let's have a call on Friday"), [])
    }

    func testGivesUpWhenThePastedTextIsGone() {
        XCTAssertEqual(CorrectionFinder.corrections(pasted: "this was dictated into the field", field: "Something entirely different now"), [])
    }
}
