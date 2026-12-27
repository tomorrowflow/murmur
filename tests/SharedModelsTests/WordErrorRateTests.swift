import XCTest
@testable import SharedModels

final class WordErrorRateTests: XCTestCase {
    func testIgnoresCaseAndPunctuation() {
        XCTAssertEqual(WordErrorRate.compute(reference: "Hello, world.", hypothesis: "hello world"), 0)
    }

    func testCountsSubstitutionInsertionDeletion() {
        // ref: the cat sat on the mat (6 words)
        // hyp: the bat sat on mat today  → 1 sub (cat→bat), 1 del (the), 1 ins (today)
        XCTAssertEqual(WordErrorRate.compute(reference: "the cat sat on the mat", hypothesis: "the bat sat on mat today"), 0.5, accuracy: 1e-9)
    }

    func testEmptyCases() {
        XCTAssertEqual(WordErrorRate.compute(reference: "", hypothesis: ""), 0)
        XCTAssertEqual(WordErrorRate.compute(reference: "one two", hypothesis: ""), 1)
    }
}
