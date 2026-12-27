import Foundation

/// A pane (Rex calls it a block) in the Rex terminal that Murmur can type into.
public struct RexPane: Equatable, Sendable {
    public let blockID: String
    public let sessionID: String
    /// What the pane shows as its name, such as "murmur@openclaw".
    public let label: String
    /// The terminal title the program in the pane set last.
    public let title: String

    public init(blockID: String, sessionID: String, label: String, title: String) {
        self.blockID = blockID
        self.sessionID = sessionID
        self.label = label
        self.title = title
    }
}

/// One Rex session and the pane focused in its active tab.
public struct RexSessionFocus: Equatable, Sendable {
    public let sessionLabel: String
    public let focused: RexPane

    public init(sessionLabel: String, focused: RexPane) {
        self.sessionLabel = sessionLabel
        self.focused = focused
    }
}

public enum RexPanes {
    /// The pane attached to tmux session `session`. rsess opens each as a pane labelled
    /// "SESSION@HOST", and tssh keeps the pane's title the same while it is attached.
    /// A label can outlive the ssh connection (the pane falls back to a local shell),
    /// so only the live title counts.
    public static func pane(forTmuxSession session: String, in panes: [RexPane]) -> RexPane? {
        guard !session.isEmpty else { return nil }
        let attached = panes.filter { $0.title.hasPrefix(session + "@") }
        return attached.first { $0.label == $0.title } ?? attached.first
    }

    /// The pane the user is looking at, from the title of Rex's front window. With one
    /// session it is that session's focused pane; otherwise the window title has to name
    /// exactly one session or focused pane. Nil when it can't be told.
    public static func focusedPane(windowTitle: String?, sessions: [RexSessionFocus]) -> RexPane? {
        if sessions.count == 1 { return sessions[0].focused }
        guard let title = windowTitle?.trimmingCharacters(in: .whitespaces), !title.isEmpty else { return nil }
        let exact = sessions.filter { [$0.sessionLabel, $0.focused.title, $0.focused.label].contains(title) }
        if exact.count == 1 { return exact[0].focused }
        let named = sessions.filter { s in
            [s.sessionLabel, s.focused.title].contains { !$0.isEmpty && title.contains($0) }
        }
        return named.count == 1 ? named[0].focused : nil
    }

    /// The bytes that type `text` into a terminal. With bracketed paste on, the program
    /// gets one paste, line breaks included; without it each line break would press
    /// Return, so they become spaces. Escape characters are dropped so the text can't
    /// end the paste early or send control sequences.
    public static func typedBytes(_ text: String, bracketedPaste: Bool) -> String {
        let clean = text.replacingOccurrences(of: "\u{1b}", with: "")
        if bracketedPaste { return "\u{1b}[200~" + clean + "\u{1b}[201~" }
        return clean.components(separatedBy: .newlines).joined(separator: " ")
    }
}
