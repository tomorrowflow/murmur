import Foundation

/// What the agent is doing before its answer streams in, read from the Gateway's `agent`
/// events. `item` events carry a display `title` for each step (a tool call, a search, a
/// command); `lifecycle` marks start, finishing and approval waits.
public enum OpenClawProgress {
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
            if data["hideFromChannelProgress"] as? Bool == true { return nil }
            if phase == "end" { return "Thinking" }
            guard let title = (data["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { return nil }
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
