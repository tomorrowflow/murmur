import Foundation
import SharedModels

/// Installs and removes Murmur's Claude Code hooks: the recap script in
/// `~/.claude/hooks/` and the entries in `~/.claude/settings.json`.
@MainActor
final class ClaudeHookInstaller: ObservableObject {
    static let shared = ClaudeHookInstaller()

    enum State: Equatable {
        case notInstalled
        case installed
        /// Installed, but the script differs from the one in this build.
        case outdated
    }

    @Published private(set) var recap: State = .notInstalled
    @Published private(set) var approvals: State = .notInstalled
    @Published private(set) var dictionary: State = .notInstalled
    @Published private(set) var lastError: String?

    private let home = FileManager.default.homeDirectoryForCurrentUser
    var settingsFile: URL { home.appendingPathComponent(".claude/settings.json") }
    var scriptFile: URL { home.appendingPathComponent(".claude/hooks/\(ClaudeHooks.scriptName)") }
    private var bundledScript: URL? { Bundle.main.url(forResource: "claude-code-recap", withExtension: "sh") }
    var canInstallRecap: Bool { bundledScript != nil }

    func refresh() {
        guard let settings = try? readSettings() else {
            recap = .notInstalled
            approvals = .notInstalled
            dictionary = .notInstalled
            return
        }
        approvals = ClaudeHooks.isInstalled(.approvals, in: settings) ? .installed : .notInstalled
        dictionary = ClaudeHooks.isInstalled(.dictionary, in: settings) ? .installed : .notInstalled
        if !ClaudeHooks.isInstalled(.recap, in: settings) {
            recap = .notInstalled
        } else if let bundled = bundledScript, let current = try? Data(contentsOf: scriptFile),
                  current == (try? Data(contentsOf: bundled)) {
            recap = .installed
        } else {
            recap = .outdated
        }
    }

    func install(_ hook: ClaudeHooks.Hook) {
        perform {
            if hook == .recap { try self.copyScript() }
            try self.writeSettings(ClaudeHooks.installing(hook, scriptPath: self.scriptFile.path, into: self.readSettings()))
        }
    }

    func uninstall(_ hook: ClaudeHooks.Hook) {
        perform {
            try self.writeSettings(ClaudeHooks.removing(hook, from: self.readSettings()))
            if hook == .recap { try? FileManager.default.removeItem(at: self.scriptFile) }
        }
    }

    private func perform(_ change: () throws -> Void) {
        do {
            try change()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }

    private enum InstallError: LocalizedError {
        case unreadableSettings
        case missingScript
        var errorDescription: String? {
            switch self {
            case .unreadableSettings: return "~/.claude/settings.json isn't valid JSON, so Murmur left it alone. Fix the file and try again."
            case .missingScript: return "This build of Murmur doesn't contain the hook script. Install Murmur with build.sh."
            }
        }
    }

    /// The parsed settings, or an empty object when the file doesn't exist yet.
    private func readSettings() throws -> [String: Any] {
        guard let data = try? Data(contentsOf: settingsFile) else { return [:] }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InstallError.unreadableSettings
        }
        return json
    }

    private func writeSettings(_ settings: [String: Any]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: settingsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: settingsFile.path) {
            let backup = settingsFile.appendingPathExtension("murmur-backup")
            try? fm.removeItem(at: backup)
            try fm.copyItem(at: settingsFile, to: backup)
        }
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: settingsFile, options: .atomic)
    }

    private func copyScript() throws {
        guard let bundled = bundledScript else { throw InstallError.missingScript }
        let fm = FileManager.default
        try fm.createDirectory(at: scriptFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: scriptFile)
        try fm.copyItem(at: bundled, to: scriptFile)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptFile.path)
    }
}
