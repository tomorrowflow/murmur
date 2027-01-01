import XCTest
@testable import SharedModels

final class ClaudeHooksTests: XCTestCase {
    private let script = "/Users/me/.claude/hooks/murmur-recap.sh"

    private let rex: [String: Any] = ["hooks": [["type": "command", "command": "rex session-start"]]]

    private var userSettings: [String: Any] {
        ["model": "opus", "hooks": ["SessionStart": [rex]]]
    }

    func testInstallAddsHookAndKeepsEverythingElse() {
        let result = ClaudeHooks.installing(.recap, scriptPath: script, into: userSettings)
        XCTAssertTrue(ClaudeHooks.isInstalled(.recap, in: result))
        XCTAssertFalse(ClaudeHooks.isInstalled(.approvals, in: result))
        XCTAssertEqual(result["model"] as? String, "opus")
        let hooks = result["hooks"] as? [String: Any]
        XCTAssertEqual((hooks?["SessionStart"] as? [[String: Any]])?.count, 1)
        let stop = hooks?["Stop"] as? [[String: Any]]
        let command = (stop?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String
        XCTAssertEqual(command, "\"\(script)\"")
    }

    func testInstallTwiceLeavesOneEntry() {
        let once = ClaudeHooks.installing(.recap, scriptPath: script, into: userSettings)
        let twice = ClaudeHooks.installing(.recap, scriptPath: script, into: once)
        XCTAssertEqual(((twice["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])?.count, 1)
    }

    func testInstallReplacesReadmeRecapScript() {
        let legacy: [String: Any] = ["hooks": ["Stop": [["hooks": [["type": "command", "command": "~/.claude/hooks/recap.sh"]]]]]]
        XCTAssertTrue(ClaudeHooks.isInstalled(.recap, in: legacy))
        let result = ClaudeHooks.installing(.recap, scriptPath: script, into: legacy)
        let stop = (result["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]]
        XCTAssertEqual(stop?.count, 1)
        XCTAssertEqual((stop?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String, "\"\(script)\"")
    }

    func testRemoveKeepsOtherHooksInTheSameEvent() {
        let other: [String: Any] = ["hooks": [["type": "command", "command": "notify.sh"]]]
        let settings: [String: Any] = ["hooks": ["Stop": [other]]]
        let installed = ClaudeHooks.installing(.recap, scriptPath: script, into: settings)
        let removed = ClaudeHooks.removing(.recap, from: installed)
        XCTAssertFalse(ClaudeHooks.isInstalled(.recap, in: removed))
        XCTAssertEqual(((removed["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])?.count, 1)
    }

    func testRemoveDropsEmptyEventsAndHooksKey() {
        let installed = ClaudeHooks.installing(.approvals, scriptPath: script, into: ["model": "opus"])
        XCTAssertTrue(ClaudeHooks.isInstalled(.approvals, in: installed))
        let removed = ClaudeHooks.removing(.approvals, from: installed)
        XCTAssertNil(removed["hooks"])
        XCTAssertEqual(removed["model"] as? String, "opus")
    }

    func testRemoveWithoutHooksIsNoOp() {
        let removed = ClaudeHooks.removing(.recap, from: userSettings)
        XCTAssertEqual((removed["hooks"] as? [String: Any])?.count, 1)
    }

    func testDictionaryHookSitsBesideTheRecapOnStop() {
        let withRecap = ClaudeHooks.installing(.recap, scriptPath: script, into: userSettings)
        let both = ClaudeHooks.installing(.dictionary, scriptPath: script, into: withRecap)
        XCTAssertTrue(ClaudeHooks.isInstalled(.dictionary, in: both))
        XCTAssertTrue(ClaudeHooks.isInstalled(.recap, in: both))
        let hooks = both["hooks"] as? [String: Any]
        XCTAssertEqual((hooks?["UserPromptSubmit"] as? [[String: Any]])?.count, 1)

        let removed = ClaudeHooks.removing(.dictionary, from: both)
        XCTAssertFalse(ClaudeHooks.isInstalled(.dictionary, in: removed))
        XCTAssertTrue(ClaudeHooks.isInstalled(.recap, in: removed))
        XCTAssertNil((removed["hooks"] as? [String: Any])?["UserPromptSubmit"])
    }

    func testDictionaryHookNeedsBothEvents() {
        var settings = ClaudeHooks.installing(.dictionary, scriptPath: script, into: [:])
        var hooks = settings["hooks"] as! [String: Any]
        hooks["UserPromptSubmit"] = nil
        settings["hooks"] = hooks
        XCTAssertFalse(ClaudeHooks.isInstalled(.dictionary, in: settings))
    }
}
