import AppKit
import Combine
import SharedModels

/// Persists dictation modes and the user's standing instructions in UserDefaults.
final class DictationModeStore: ObservableObject {
    static let shared = DictationModeStore()

    private static let modesKey = "dictation.modes"
    static let instructionsKey = "dictation.userInstructions"
    static let aboutMeKey = "dictation.aboutMe"

    @Published var modes: [DictationMode] {
        didSet { save() }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.modesKey),
           let decoded = try? JSONDecoder().decode([DictationMode].self, from: data) {
            modes = decoded
        } else {
            modes = DictationMode.defaults
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(modes) else { return }
        UserDefaults.standard.set(data, forKey: Self.modesKey)
    }

    var hasWebsiteModes: Bool { modes.contains { $0.enabled && !$0.domains.isEmpty } }

    func match(bundleID: String?, host: String?) -> DictationMode? {
        DictationModeMatcher.match(modes, bundleID: bundleID, host: host)
    }

    var userInstructions: String { UserDefaults.standard.string(forKey: Self.instructionsKey) ?? "" }
    var aboutMe: String { UserDefaults.standard.string(forKey: Self.aboutMeKey) ?? "" }
}

/// Reads the front tab's URL from a browser over Apple Events.
enum BrowserContext {
    private static let safariFamily: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]
    private static let chromiumFamily: Set<String> = [
        "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac",
        "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
    ]

    static func isBrowser(_ bundleID: String) -> Bool {
        safariFamily.contains(bundleID) || chromiumFamily.contains(bundleID)
    }

    /// Calls back on main with the host, or nil if the app isn't a supported browser,
    /// Murmur lacks Automation permission, or no tab is open.
    static func fetchHost(for app: NSRunningApplication, completion: @escaping (String?) -> Void) {
        guard let bundleID = app.bundleIdentifier else { return completion(nil) }
        let source: String
        if safariFamily.contains(bundleID) {
            source = "tell application id \"\(bundleID)\" to get URL of front document"
        } else if chromiumFamily.contains(bundleID) {
            source = "tell application id \"\(bundleID)\" to get URL of active tab of front window"
        } else {
            return completion(nil)
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue
            if let error { NSLog("BrowserContext: \(bundleID) URL lookup failed: \(error)") }
            let host = result.flatMap { URL(string: $0)?.host }.map(DictationModeMatcher.normalizeDomain)
            DispatchQueue.main.async { completion(host) }
        }
    }
}
