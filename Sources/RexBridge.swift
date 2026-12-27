import AppKit
import SharedModels

/// Talks to the Rex terminal through its `rex` command: finds panes and types into them
/// without bringing them forward. Every call runs `rex` and waits, so call it off the
/// main thread.
enum RexBridge {
    static let bundleID = "com.superlogical.rex"

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    private static let executable: URL? = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            home + "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
            "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex",
        ].first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }()

    /// The pane attached to tmux session `tmuxSession` (a remote recap's terminal).
    static func pane(forTmuxSession tmuxSession: String) -> RexPane? {
        guard isRunning else { return nil }
        // Reading a title costs a call per pane, so first try the panes named for the session.
        let sessions = sessionIDs()
        let named = sessions.flatMap { panes(in: $0, titlesWhere: { $0.hasPrefix(tmuxSession + "@") }) }
        return RexPanes.pane(forTmuxSession: tmuxSession, in: named)
            ?? RexPanes.pane(forTmuxSession: tmuxSession, in: sessions.flatMap { panes(in: $0) })
    }

    /// The pane focused in the session Rex shows (AppleScript tells which session that is).
    static func focusedPane() -> RexPane? {
        guard isRunning,
              let session = appleScript("tell application \"Rex\" to get id of current session")?
                .split(separator: "/").last.map(String.init),
              let view = json(["api", "call", "session.view", jsonString(["session_id": session])]),
              let active = view["active_window_id"] as? String,
              let window = (view["windows"] as? [[String: Any]])?.first(where: { $0["window_id"] as? String == active }),
              let block = window["focused_block_id"] as? String else {
            NSLog("Rex: couldn't tell the focused pane")
            return nil
        }
        let label = panes(in: session, titlesWhere: { _ in false }).first { $0.blockID == block }?.label ?? ""
        let pane = RexPane(blockID: block, sessionID: session, label: label, title: title(of: block, in: session))
        NSLog("Rex: focused pane \(pane.label) (\(pane.title))")
        return pane
    }

    /// Types `text` into `pane` as a paste, then presses Return if asked. The pane stays
    /// where it is; nothing comes to the front. False if Rex refused or isn't there.
    static func type(_ text: String, into pane: RexPane, pressReturn: Bool) -> Bool {
        let bracketed = (json(["block", "call", "-s", pane.sessionID, "-b", pane.blockID, "modes"])?["modes"] as? [[String: Any]])?
            .contains { $0["name"] as? String == "bracketed_paste" && $0["set"] as? Bool == true } ?? false
        guard write(RexPanes.typedBytes(text, bracketedPaste: bracketed), to: pane) else { return false }
        if pressReturn {
            // A Return in the same write can arrive as part of the paste; send it on its own.
            Thread.sleep(forTimeInterval: 0.15)
            return write("\r", to: pane)
        }
        return true
    }

    /// Brings Rex to the front showing `pane`'s session, with `pane` focused.
    static func show(_ pane: RexPane) {
        _ = run(["api", "call", "session.focus_block", jsonString(["session_id": pane.sessionID, "block_id": pane.blockID])])
        _ = appleScript("tell application \"Rex\" to show (first session whose id ends with \"\(pane.sessionID)\")")
    }

    /// Output of an AppleScript run by osascript (Murmur needs Automation access to Rex).
    private static func appleScript(_ source: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            NSLog("Rex: AppleScript failed: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
            return nil
        }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - rex

    private static func sessionIDs() -> [String] {
        (json(["ls", "--json"])?["sessions"] as? [[String: Any]])?.compactMap { $0["session_id"] as? String } ?? []
    }

    /// The terminal panes of `session`, with titles read for those whose label passes `titlesWhere`.
    private static func panes(in session: String, titlesWhere wantsTitle: (String) -> Bool = { _ in true }) -> [RexPane] {
        let blocks = json(["block", "ls", "-s", session, "--json"])?["blocks"] as? [[String: Any]] ?? []
        return blocks.compactMap { b in
            guard let id = b["block_id"] as? String,
                  (b["flavor"] as? String ?? "").contains("terminal") else { return nil }
            let label = b["label"] as? String ?? ""
            return RexPane(blockID: id, sessionID: session, label: label, title: wantsTitle(label) ? title(of: id, in: session) : "")
        }
    }

    private static func title(of block: String, in session: String) -> String {
        json(["block", "call", "-s", session, "-b", block, "title"])?["title"] as? String ?? ""
    }

    private static func write(_ data: String, to pane: RexPane) -> Bool {
        run(["block", "call", "-s", pane.sessionID, "-b", pane.blockID, "write", jsonString(["data": data])]) != nil
    }

    private static func jsonString(_ object: [String: String]) -> String {
        (try? JSONSerialization.data(withJSONObject: object)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    private static func json(_ args: [String]) -> [String: Any]? {
        run(args).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// Output of `rex ARGS`, or nil if it failed or took longer than 3 s. Never starts a
    /// Rex server that isn't running.
    private static func run(_ args: [String]) -> Data? {
        guard let executable else { return nil }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--autostart=false", "--timeout", "3s"] + args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            NSLog("Rex: \(args.prefix(3).joined(separator: " ")) failed (exit \(process.terminationStatus))")
            return nil
        }
        return data
    }
}
