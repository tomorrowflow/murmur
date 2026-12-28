import XCTest
@testable import SharedModels

final class RexPanesTests: XCTestCase {
    private func pane(_ id: String, label: String, title: String, session: String = "s1") -> RexPane {
        RexPane(blockID: id, sessionID: session, label: label, title: title)
    }

    func testFindsTheAttachedTmuxPaneByItsTitle() {
        let panes = [pane("a", label: "main@openclaw", title: "frogger@Mac:~/.config/rex"),
                     pane("b", label: "main@openclaw", title: "main@openclaw"),
                     pane("c", label: "murmur@openclaw", title: "murmur@openclaw")]
        XCTAssertEqual(RexPanes.pane(forTmuxSession: "main", in: panes)?.blockID, "b",
                       "a pane whose label is stale (a local shell now) is skipped")
        XCTAssertEqual(RexPanes.pane(forTmuxSession: "murmur", in: panes)?.blockID, "c")
        XCTAssertNil(RexPanes.pane(forTmuxSession: "mur", in: panes))
        XCTAssertNil(RexPanes.pane(forTmuxSession: "", in: panes))
    }

    func testTypedBytes() {
        XCTAssertEqual(RexPanes.typedBytes("one\ntwo", bracketedPaste: true), "\u{1b}[200~one\ntwo\u{1b}[201~")
        XCTAssertEqual(RexPanes.typedBytes("one\ntwo", bracketedPaste: false), "one two")
        XCTAssertEqual(RexPanes.typedBytes("a\u{1b}[201~b", bracketedPaste: true), "\u{1b}[200~a[201~b\u{1b}[201~")
    }
}
