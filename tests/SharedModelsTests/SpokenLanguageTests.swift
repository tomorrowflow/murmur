import XCTest
@testable import SharedModels

final class SpokenLanguageTests: XCTestCase {
    func testGermanSpeechIsNotEnglish() {
        let verdict = SpokenLanguage.verdict(for: "und ich habe bemerkt dass die letzte Seite noch eine Frage zum Datum enthält")
        guard case .other(let code, _) = verdict else { return XCTFail("got \(verdict)") }
        XCTAssertEqual(code, "de")
    }

    func testEnglishSpeechIsEnglish() {
        XCTAssertEqual(SpokenLanguage.verdict(for: "work through the proposed changes and validate them against the code base"), .english)
    }

    func testTooFewWordsIsUnsure() {
        XCTAssertEqual(SpokenLanguage.verdict(for: "okay ja"), .unsure)
        XCTAssertEqual(SpokenLanguage.verdict(for: ""), .unsure)
    }
}
