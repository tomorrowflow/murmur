import XCTest
@testable import SharedModels

final class OpenClawSpokenSentencesTests: XCTestCase {
    private let story = """
    # The Lighthouse

    Mara had kept the light for **forty years**, and she knew every sound the tower made. One night the lamp went dark. \
    She climbed the stairs with a candle. Hi. The wind was loud, but she heard a knock at the door below. \
    "Who is there?" she called. Nobody answered! She waited for a long time, then went down to look.

    - The door was open.
    - The sand outside showed small footprints, leading to the sea.

    By morning the lamp worked again, and Mara never learned who had fixed it.
    """

    /// The overlay highlights by index, and the speech queue fixes each complete sentence the
    /// moment it arrives. So the complete sentences of any streamed prefix must stay unchanged
    /// once the rest of the answer arrives.
    func testSentencesQueuedWhileStreamingKeepTheirIndex() {
        let full = OpenClawResponseFilter.spokenSentences(story)
        XCTAssertGreaterThan(full.count, 4)
        var prefix = ""
        for character in story {
            prefix.append(character)
            let complete = OpenClawResponseFilter.spokenSentences(prefix).dropLast()
            XCTAssertEqual(Array(complete), Array(full.prefix(complete.count)),
                           "changed after streaming: \(prefix.suffix(40))")
            if Array(complete) != Array(full.prefix(complete.count)) { return }
        }
    }
}
