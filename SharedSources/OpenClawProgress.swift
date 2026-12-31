import Foundation

/// What the agent is doing before its answer streams in, read from the Gateway's `agent`
/// events. `item` events carry a display `title` for each step (a tool call, a search, a
/// command); `lifecycle` marks start, finishing and approval waits.
public enum OpenClawProgress {
    /// Placeholder titles a step carries before its tool is known.
    private static let genericTitles: Set<String> = ["tool", "preamble", "assistant", "message"]

    private static let friendlyTitles: [String: String] = [
        "web search": "Searching the web",
        "web fetch": "Reading a web page",
        "gbrain recall": "Checking its memory",
        "memory search": "Checking its memory",
        "exec": "Running a command",
        "bash": "Running a command",
        "read": "Reading a file",
        "write": "Writing a file",
        "edit": "Editing a file",
    ]

    /// The stage to show for one `agent` event, or nil when the event doesn't change it.
    public static func stage(stream: String, data: [String: Any]) -> String? {
        let phase = data["phase"] as? String
        switch stream {
        case "lifecycle":
            switch phase {
            case "start", "approval-resolved": return "Thinking"
            case "finishing": return "Finishing the answer"
            case "waiting-approval": return "Waiting for approval on the gateway"
            default: return nil
            }
        case "item":
            // A step's end changes nothing: the next step, or the answer, follows within moments,
            // and switching back to "Thinking" in between only makes the line flicker.
            if data["hideFromChannelProgress"] as? Bool == true || phase == "end" { return nil }
            guard (data["kind"] as? String)?.lowercased() != "preamble",
                  let title = (data["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty, !genericTitles.contains(title.lowercased()) else { return nil }
            if let friendly = friendlyTitles[title.lowercased()] { return friendly }
            return title.count > 80 ? String(title.prefix(79)) + "…" : title
        case "approval":
            return phase == "resolved" ? "Thinking" : "Waiting for approval on the gateway"
        case "thinking":
            return "Thinking"
        case "compaction":
            return "Compacting the conversation"
        default:
            return nil
        }
    }
}
