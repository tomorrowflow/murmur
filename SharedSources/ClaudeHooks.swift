import Foundation

/// Murmur's entries in Claude Code's settings.json (`~/.claude/settings.json`).
///
/// Works on the parsed JSON so the user's other settings and hooks survive untouched.
/// Shape: `hooks.<Event> = [{ "matcher"?: …, "hooks": [{ "type": …, … }] }]`.
public enum ClaudeHooks {
    public enum Hook: CaseIterable {
        /// Stop hook: sends Claude's last message to Read Aloud.
        case recap
        /// PreToolUse hook: lets Murmur auto-approve tool requests.
        case approvals
        /// UserPromptSubmit and Stop hooks: send each prompt and Claude's answer to Murmur,
        /// which learns misheard words from the prompts it dictated.
        case dictionary

        var events: [String] {
            switch self {
            case .recap: return ["Stop"]
            case .approvals: return ["PreToolUse"]
            case .dictionary: return ["UserPromptSubmit", "Stop"]
            }
        }
    }

    public static let scriptName = "murmur-recap.sh"
    public static let approvalsURL = "http://127.0.0.1:7878/api/v1/claude/permission-check"
    /// Takes both events; the body's hook_event_name tells them apart.
    public static let dictionaryURL = "http://127.0.0.1:7878/api/v1/claude/dictation-learning"

    public static func isInstalled(_ hook: Hook, in settings: [String: Any]) -> Bool {
        hook.events.allSatisfy { event in
            groups(event, in: settings).contains { group in
                (group["hooks"] as? [[String: Any]])?.contains { belongs($0, to: hook) } == true
            }
        }
    }

    /// `settings` with exactly one Murmur entry for `hook`, replacing older ones
    /// (including a hand-installed `recap.sh` from the README).
    public static func installing(_ hook: Hook, scriptPath: String, into settings: [String: Any]) -> [String: Any] {
        var result = removing(hook, from: settings)
        let entry: [String: Any]
        switch hook {
        case .recap:
            entry = ["type": "command", "command": "\"\(scriptPath)\""]
        case .approvals:
            entry = ["type": "http", "url": approvalsURL, "timeout": 10]
        case .dictionary:
            // Murmur answers at once and learns later, so Claude never waits on it.
            entry = ["type": "http", "url": dictionaryURL, "timeout": 5]
        }
        var hooks = result["hooks"] as? [String: Any] ?? [:]
        for event in hook.events {
            var list = hooks[event] as? [[String: Any]] ?? []
            list.append(["hooks": [entry]])
            hooks[event] = list
        }
        result["hooks"] = hooks
        return result
    }

    /// `settings` without Murmur's entries for `hook`; empty groups and events are dropped.
    public static func removing(_ hook: Hook, from settings: [String: Any]) -> [String: Any] {
        guard var hooks = settings["hooks"] as? [String: Any] else { return settings }
        for event in hook.events {
            guard let list = hooks[event] as? [[String: Any]] else { continue }
            let kept: [[String: Any]] = list.compactMap { group in
                guard let inner = group["hooks"] as? [[String: Any]] else { return group }
                let remaining = inner.filter { !belongs($0, to: hook) }
                if remaining.isEmpty { return nil }
                var copy = group
                copy["hooks"] = remaining
                return copy
            }
            hooks[event] = kept.isEmpty ? nil : kept
        }
        var result = settings
        result["hooks"] = hooks.isEmpty ? nil : hooks
        return result
    }

    private static func groups(_ event: String, in settings: [String: Any]) -> [[String: Any]] {
        (settings["hooks"] as? [String: Any])?[event] as? [[String: Any]] ?? []
    }

    private static func belongs(_ entry: [String: Any], to hook: Hook) -> Bool {
        switch hook {
        case .recap:
            let command = (entry["command"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            return command.hasSuffix(scriptName) || command.hasSuffix("/recap.sh")
        case .approvals:
            return (entry["url"] as? String)?.hasSuffix("/api/v1/claude/permission-check") == true
        case .dictionary:
            return (entry["url"] as? String)?.hasSuffix("/api/v1/claude/dictation-learning") == true
        }
    }
}
