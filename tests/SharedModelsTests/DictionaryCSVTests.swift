import XCTest
@testable import SharedModels

final class DictionaryCSVTests: XCTestCase {
    private func word(_ spoken: String, _ written: String, context: String? = nil) -> DictionaryEntry {
        DictionaryEntry(kind: .word, spoken: spoken, written: written, context: context)
    }

    func testWordsBecomeTermsWithTheirMisheardSpellings() {
        let entries = [
            word("cloud code", "Claude Code", context: "tool"),
            word("clawed code", "Claude Code"),
            word("", "GitHub"),
            DictionaryEntry(kind: .snippet, spoken: "my link", written: "https://example.com"),
        ]
        XCTAssertEqual(DictionaryCSV.terms(from: entries), [
            .init(term: "Claude Code", soundsLike: ["cloud code", "clawed code"], context: "tool"),
            .init(term: "GitHub"),
        ])
    }

    func testSpellingsWhishperWouldRefuseAreLeftOut() {
        let entries = [
            word("a", "Anna"),             // a single letter
            word("x|y", "Anna"),           // the separator
            word("anna", "Hanne"),         // already the term Anna
            word("hanna", "Anna"),
            word("hanna", "Hanne"),        // already a spelling of Anna
            word("B", "B"),
        ]
        XCTAssertEqual(DictionaryCSV.terms(from: entries), [
            .init(term: "Anna", soundsLike: ["hanna"]),
            .init(term: "Hanne"),
        ])
    }

    func testWrittenFileReadsBack() throws {
        let terms: [DictionaryCSV.Term] = [
            .init(term: "Müller, Söhne", soundsLike: ["Müller Sohn", "Miller Söhne"], context: "the \"big\" one"),
            .init(term: "Anna"),
        ]
        let data = DictionaryCSV.write(terms)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).hasPrefix("\u{FEFF}Term,Sounds like,Context\n"))
        XCTAssertEqual(try DictionaryCSV.read(data), terms)
    }

    func testReadsWhishperAndExcelFiles() throws {
        // The sample from whishper-reloaded's own CSV test: ";" separators, columns in any order.
        let semicolons = Data("Context;TERM;Long form;Sounds like\r\nperson;Anna;;Hanna|Ana\r\n;;;\r\n;Ben\r\n".utf8)
        XCTAssertEqual(try DictionaryCSV.read(semicolons), [
            .init(term: "Anna", soundsLike: ["Hanna", "Ana"], context: "person"),
            .init(term: "Ben"),
        ])
        let multiline = Data("Term,Context\n\"Voltara\",\"line one\nline two\"\n".utf8)
        XCTAssertEqual(try DictionaryCSV.read(multiline), [.init(term: "Voltara", context: "line one line two")])
    }

    func testRefusesFilesItCannotRead() {
        XCTAssertThrowsError(try DictionaryCSV.read(Data("Word,Other\nx,y\n".utf8))) {
            XCTAssertEqual($0 as? DictionaryCSV.ReadError, .noTermColumn)
        }
        XCTAssertThrowsError(try DictionaryCSV.read(Data([0xFF, 0xFE, 0x00]))) {
            XCTAssertEqual($0 as? DictionaryCSV.ReadError, .notUTF8)
        }
    }

    func testImportMergesIntoExistingWords() {
        let entries = [word("voltera", "voltara"), word("nord wint", "Nordwind")]
        let (merged, summary) = DictionaryCSV.merge([
            .init(term: "Voltara", soundsLike: ["Voltera", "Woltara"], context: "company"),
            .init(term: "Ben", soundsLike: ["nord wint"]),
            .init(term: "Anna"),
        ], into: entries)

        XCTAssertEqual(summary, .init(added: 2, updated: 1, skipped: ["nord wint"]))
        XCTAssertEqual(merged.map(\.written), ["Voltara", "Nordwind", "Voltara", "Ben", "Anna"])
        XCTAssertEqual(merged.map(\.spoken), ["voltera", "nord wint", "Woltara", "", ""])
        XCTAssertEqual(merged[0].context, "company")
        XCTAssertEqual(merged[2].context, "company")
    }

    func testImportingAnExportChangesNothing() throws {
        let entries = [word("cloud code", "Claude Code", context: "tool"), word("", "GitHub")]
        let terms = try DictionaryCSV.read(DictionaryCSV.write(DictionaryCSV.terms(from: entries)))
        let (merged, summary) = DictionaryCSV.merge(terms, into: entries)
        XCTAssertEqual(merged, entries)
        XCTAssertEqual(summary.added, 0)
    }
}
