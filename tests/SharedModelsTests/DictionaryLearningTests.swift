import XCTest
@testable import SharedModels

final class DictionaryLearningTests: XCTestCase {
    func testRecordsRoundTripThroughTheFile() {
        let records = [DictationRecord(source: "murmur", time: "2026-12-01T10:00:00Z", text: "open claw is down", raw: "open claw is town", app: "Rex"),
                       DictationRecord(source: "claude-code", text: "check the cloud code hook", reply: "The Claude Code hook…")]
        let data = DictationRecords.jsonl(records)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).hasPrefix("{\"created\":"))
        XCTAssertEqual(DictationRecords.read(data), records)
    }

    func testReadsTheScriptsOutput() {
        let file = """
        {"format": "murmur-dictations", "version": 1, "created": "2027-01-01T14:35:56+00:00", "records": 1}
        {"source": "claude-code", "time": "2026-12-27T08:51:58Z", "text": "Check RAX for this", "reply": "Rex has a command-line tool"}
        """
        XCTAssertEqual(DictationRecords.read(Data(file.utf8)),
                       [DictationRecord(source: "claude-code", time: "2026-12-27T08:51:58Z", text: "Check RAX for this", reply: "Rex has a command-line tool")])
    }

    func testSpokenMessagesOnly() {
        XCTAssertTrue(DictationRecords.isSpoken("Can you check the open claw logs?"))
        XCTAssertFalse(DictationRecords.isSpoken("yes"))
        XCTAssertFalse(DictationRecords.isSpoken("<command-name>/clear</command-name>"))
        XCTAssertFalse(DictationRecords.isSpoken(String(repeating: "log line ", count: 1000)))
    }

    func testBatchesStayUnderTheLimit() {
        let records = (0..<10).map { _ in DictationRecord(source: "murmur", text: String(repeating: "x", count: 100)) }
        let batches = DictationRecords.batches(records, maxCharacters: 400)
        XCTAssertEqual(batches.map(\.count), [2, 2, 2, 2, 2])
        XCTAssertEqual(DictationRecords.batches([], maxCharacters: 400).count, 0)
    }

    func testPromptMatchesWhatMurmurPasted() {
        let dictated = "Can you check the cloud code hook in the settings"
        XCTAssertTrue(DictationRecords.matchesDictation("Can you check the Claude Code hook in the settings?", dictated: dictated))
        XCTAssertFalse(DictationRecords.matchesDictation("run the tests again please", dictated: dictated))
    }

    func testFindsTheCSVInAnAnswer() throws {
        let fenced = "Here it is:\n```csv\nTerm,Sounds like,Context\nRex,RAX,terminal\n```\n\n1. RAX → Rex"
        XCTAssertEqual(try DictionaryCSV.read(XCTUnwrap(DictionaryLearningPrompt.csv(in: fenced))),
                       [.init(term: "Rex", soundsLike: ["RAX"], context: "terminal")])
        let bare = "Term,Sounds like,Context\nRex,RAX,terminal\n\nThe 10 corrections…"
        XCTAssertEqual(try DictionaryCSV.read(XCTUnwrap(DictionaryLearningPrompt.csv(in: bare))).count, 1)
        XCTAssertNil(DictionaryLearningPrompt.csv(in: "I found nothing."))
    }

    /// The prompt in the doc is the one the app sends, so both give the same dictionary.
    func testTheDocumentedPromptIsTheAppsPrompt() throws {
        let doc = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../docs/DICTIONARY-FROM-CHATS.md")
        let text = try String(contentsOf: doc, encoding: .utf8)
        XCTAssertTrue(text.contains(DictionaryLearningPrompt.instructions),
                      "Update docs/DICTIONARY-FROM-CHATS.md or DictionaryLearningPrompt.instructions so they match")
    }

    func testExcerptShowsTheWordsAroundTheMisheardPhrase() {
        let text = "Yesterday afternoon I asked cloud code to refactor the overlay, and it worked out fine."
        XCTAssertEqual(DictationRecords.excerpt(of: "Cloud Code", in: text, radius: 20),
                       "…afternoon I asked cloud code to refactor the…")
        XCTAssertEqual(DictationRecords.excerpt(of: "cloud code", in: "cloud code works", radius: 20), "cloud code works")
    }

    func testExcerptMatchesWholeWordsOnly() {
        XCTAssertNil(DictationRecords.excerpt(of: "rax", in: "the syntax is fine"))
        XCTAssertEqual(DictationRecords.excerpt(of: "rax", in: "syntax, then rax opens", radius: 6), "…then rax opens")
    }

    func testExampleFallsBackToTheRawTranscript() {
        let records = [DictationRecord(source: "murmur", time: nil, text: "Open OpenClaw now", raw: "Open open claw now",
                                       reply: nil, app: nil)]
        XCTAssertEqual(DictationRecords.example(of: "open claw", in: records), "Open open claw now")
        XCTAssertNil(DictationRecords.example(of: "ghost tty", in: records))
    }
}
