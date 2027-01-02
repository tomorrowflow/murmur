import AppKit
import SwiftUI
import SharedModels

/// The person's Hugging Face token, used to download gated models (NeuTTS). Signing in needs no command line:
/// Murmur opens the token page with the read-only preset and picks the new token up from the clipboard.
@MainActor
final class HuggingFaceAccount: ObservableObject {
    enum Status: Equatable {
        case signedOut
        case checking
        /// Token works and NeuTTS can be downloaded.
        case ready(user: String)
        /// Token works, but the NeuTTS terms aren't accepted yet.
        case noAccess(user: String)
        case invalid
        case unreachable(String)

        var blocksDownload: Bool {
            switch self {
            case .noAccess, .invalid: return true
            default: return false
            }
        }
    }

    static let shared = HuggingFaceAccount()

    static let newTokenPage = URL(string: "https://huggingface.co/settings/tokens/new?preset=read-only")!
    static let modelPage = URL(string: "https://huggingface.co/neuphonic/neutts-mini-1")!
    static let cliTokenFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/token")

    @Published private(set) var token: String? = SecretsStore.get(NeuTTSEngine.tokenKey).flatMap { $0.isEmpty ? nil : $0 }
    @Published private(set) var status: Status = .signedOut
    @Published private(set) var waitingForClipboard = false

    private var clipboardTimer: Timer?
    private var lastChangeCount = 0

    private init() {
        if token != nil { Task { await check() } }
    }

    var hasCLIToken: Bool { cliToken != nil }

    private var cliToken: String? {
        (try? String(contentsOf: Self.cliTokenFile, encoding: .utf8))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap(Self.parseToken)
    }

    /// A Hugging Face user access token, or nil.
    static func parseToken(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.range(of: #"^hf_[A-Za-z0-9._-]{30,}$"#, options: .regularExpression) != nil ? t : nil
    }

    // MARK: Signing in

    /// Opens the token page and watches the clipboard for five minutes.
    func beginSignIn() {
        NSWorkspace.shared.open(Self.newTokenPage)
        lastChangeCount = NSPasteboard.general.changeCount
        waitingForClipboard = true
        clipboardTimer?.invalidate()
        let started = Date()
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollClipboard(started: started) }
        }
    }

    func cancelSignIn() {
        clipboardTimer?.invalidate()
        clipboardTimer = nil
        waitingForClipboard = false
    }

    private func pollClipboard(started: Date) {
        if Date().timeIntervalSince(started) > 300 { cancelSignIn(); return }
        let board = NSPasteboard.general
        guard board.changeCount != lastChangeCount else { return }
        lastChangeCount = board.changeCount
        guard let token = board.string(forType: .string).flatMap(Self.parseToken) else { return }
        cancelSignIn()
        // The token is a secret: don't leave it on the clipboard (or in clipboard managers' next read).
        board.clearContents()
        Task {
            await use(token)
            if case .invalid = status { return }
            AppNotifier.notify(title: "Signed in to Hugging Face", body: "Murmur took the token from the clipboard and cleared it.")
        }
    }

    func use(_ text: String) async {
        guard let parsed = Self.parseToken(text) else { status = .invalid; return }
        token = parsed
        SecretsStore.set(parsed, forKey: NeuTTSEngine.tokenKey)
        await check()
    }

    func useCLIToken() async {
        if let cliToken { await use(cliToken) }
    }

    func signOut() {
        cancelSignIn()
        token = nil
        SecretsStore.set(nil, forKey: NeuTTSEngine.tokenKey)
        status = .signedOut
    }

    // MARK: Checking

    /// Who the token belongs to, then whether it may read NeuTTS (a gated repo).
    func check() async {
        guard let token else { status = .signedOut; return }
        status = .checking
        do {
            guard let user = try await Self.whoami(token) else { status = .invalid; return }
            status = try await Self.canRead(NeuTTSEngine.accessCheckURL, token: token)
                ? .ready(user: user) : .noAccess(user: user)
        } catch {
            status = .unreachable(error.localizedDescription)
        }
    }

    /// The account name, or nil when Hugging Face rejects the token.
    nonisolated static func whoami(_ token: String) async throws -> String? {
        var request = URLRequest(url: URL(string: "https://huggingface.co/api/whoami-v2")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return json?["name"] as? String ?? "your account"
    }

    /// Whether the token may download `file`; Hugging Face answers 403 until the repo's terms are accepted.
    nonisolated static func canRead(_ file: URL, token: String) async throws -> Bool {
        var request = URLRequest(url: file)
        request.httpMethod = "HEAD"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (200..<400).contains(code)
    }
}

struct HuggingFaceSection: View {
    @ObservedObject private var account = HuggingFaceAccount.shared
    @State private var pasted = ""
    @State private var showPaste = false

    var body: some View {
        Section {
            statusRow
            if account.waitingForClipboard {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Waiting for the token…")
                        Spacer()
                        Button("Cancel") { account.cancelSignIn() }
                    }
                    Text("On the page that opened: sign in, name the token (e.g. Murmur), click Create token, then Copy. Murmur picks it up from the clipboard.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            if showPaste {
                HStack {
                    SecureField("hf_…", text: $pasted)
                    Button("Save") {
                        Task { await account.use(pasted); pasted = ""; showPaste = false }
                    }
                    .disabled(HuggingFaceAccount.parseToken(pasted) == nil)
                }
            }
            buttons
        } header: {
            Text("Hugging Face")
        } footer: {
            SettingsFooter {
                Text("Needed to download NeuTTS, whose model is free but asks you to accept its terms. A read-only token is enough. It's kept in the Keychain and only sent to huggingface.co.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder private var statusRow: some View {
        switch account.status {
        case .signedOut:
            Label("Not signed in", systemImage: "person.crop.circle.badge.questionmark").foregroundColor(.secondary)
        case .checking:
            HStack { ProgressView().controlSize(.small); Text("Checking the token…").foregroundColor(.secondary) }
        case .ready(let user):
            Label("Signed in as \(user) · NeuTTS: access granted", systemImage: "checkmark.circle.fill").foregroundColor(.green)
        case .noAccess(let user):
            VStack(alignment: .leading, spacing: 6) {
                Label("Signed in as \(user) · NeuTTS: terms not accepted yet", systemImage: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                HStack {
                    Button("Open Model Page") { NSWorkspace.shared.open(HuggingFaceAccount.modelPage) }
                    Button("Check Again") { Task { await account.check() } }
                }
                Text("Accept the terms on the model page while signed in as \(user), then check again.")
                    .font(.caption).foregroundColor(.secondary)
            }
        case .invalid:
            Label("Hugging Face didn't accept this token", systemImage: "xmark.octagon.fill").foregroundColor(.red)
        case .unreachable(let message):
            HStack {
                Label("Couldn't reach Hugging Face: \(message)", systemImage: "wifi.exclamationmark").foregroundColor(.orange)
                Spacer()
                Button("Try Again") { Task { await account.check() } }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack {
            if account.token == nil || account.status == .invalid {
                Button("Sign In with Hugging Face…") { account.beginSignIn() }
                    .disabled(account.waitingForClipboard)
                if !showPaste { Button("Paste a Token") { showPaste = true } }
                if account.hasCLIToken {
                    Button("Use Token from hf auth login") { Task { await account.useCLIToken() } }
                }
            } else {
                Button("Sign Out") { account.signOut() }
            }
        }
    }
}
