import Cocoa
import SwiftUI
import SharedModels

/// Posted when the LAN-exposure toggle changes. Observed in main.swift to
/// restart the HTTP listener on the new bind address.
extension Notification.Name {
    static let claudeExposeToLanDidChange = Notification.Name("claudeExposeToLanDidChange")
    static let recapEnabledDidChange = Notification.Name("recapEnabledDidChange")
}

/// The Claude Code page (recaps, tool approvals) or the Network page (LAN API, hosts); they share one model.
struct ClaudeSettingsView: View {
    enum Part { case claudeCode, network }
    let part: Part
    @StateObject private var viewModel = ClaudeSettingsViewModel()
    @ObservedObject private var hooks = ClaudeHookInstaller.shared

    var body: some View {
        Form {
            if part == .claudeCode { claudeCodeSections } else { networkSections }
        }
        .formStyle(.grouped)
        .onAppear {
            viewModel.load()
            viewModel.reloadHosts()
            hooks.refresh()
        }
        // The menu bar can switch recaps while this page is open.
        .onReceive(NotificationCenter.default.publisher(for: .recapEnabledDidChange)) { _ in
            viewModel.load()
        }
        .onReceive(NotificationCenter.default.publisher(for: ClaudeHostRegistry.didChangeNotification)) { _ in
            viewModel.reloadHosts()
        }
    }

    @ViewBuilder private var claudeCodeSections: some View {
        Section {
            ClaudeHookRow(
                hook: .recap, title: "Recap hook",
                detail: "Sends Claude's last message to Read Aloud when a turn ends.",
                state: hooks.recap, enabled: hooks.canInstallRecap)
            ClaudeHookRow(
                hook: .approvals, title: "Tool approval hook",
                detail: "Lets Murmur answer Claude Code's permission prompts (see Tools below).",
                state: hooks.approvals, enabled: true)
            ClaudeHookRow(
                hook: .dictionary, title: "Dictionary hook",
                detail: "Learns misheard words from the prompts you dictate and Claude's answers; they appear in Settings → Dictionary → Suggestions.",
                state: hooks.dictionary, enabled: true)
            if let error = hooks.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Hooks")
        } footer: {
            SettingsFooter {
                Text("Murmur adds its hooks to ~/.claude/settings.json and keeps your other settings. The previous file is saved as settings.json.murmur-backup. Claude Code sessions that are already running pick up the change after a restart.")
            }
        }

        Section {
            Toggle("Read recaps aloud", isOn: $viewModel.recapEnabled)
            Toggle("Reply by voice after the recap", isOn: $viewModel.recapReplyByVoice)
                .disabled(!viewModel.recapEnabled)
            FeatureVoicePicker(feature: .recaps)
                .disabled(!viewModel.recapEnabled)
            Picker("Before reading", selection: $viewModel.recapPreprocessMode) {
                Text("Read the message as it is").tag("none")
                Text("Remove code, paths and markdown").tag("regex")
                Text("Summarize it with the LLM").tag("ollama")
            }
            .disabled(!viewModel.recapEnabled)
        } header: {
            Text("Recaps")
        } footer: {
            SettingsFooter {
                Text("Turn recaps off when you don't want them for a while: the hook stays installed and Murmur ignores it. You can also switch them from the menu bar. With \"Reply by voice\", the mic opens after the recap and your answer goes into the terminal Claude Code runs in.")
            }
        }

        Section {
            Toggle("Auto-approve tool requests", isOn: $viewModel.autoApproveTools)
                .disabled(hooks.approvals == .notInstalled)
        } header: {
            Text("Tools")
        } footer: {
            SettingsFooter {
                Text(hooks.approvals == .notInstalled
                     ? "Install the tool approval hook above to use this."
                     : "On: Claude Code runs tools without asking, and each approval is logged in History → Approvals. Off: Claude Code asks as usual.")
            }
        }
    }

    @ViewBuilder private var networkSections: some View {
                Section("HTTP API") {
                    Toggle(isOn: $viewModel.exposeToLan) {
                        HStack {
                            Text("Expose HTTP API to LAN")
                                .frame(width: 220, alignment: .leading)
                            Text(viewModel.exposeToLan ? "Listening on 0.0.0.0:7878" : "Localhost only (127.0.0.1:7878)")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }

                    Text("Off: only hooks on this Mac can reach Murmur. On: LAN hosts can POST to Murmur, but remote IPs must be approved below before any request is processed.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                Section("Approved Hosts") {
                    if !viewModel.exposeToLan {
                        Text("Enable \"Expose HTTP API to LAN\" above to allow remote hosts. Localhost hooks work regardless.")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .padding(.vertical, 4)
                    } else if viewModel.pending.isEmpty && viewModel.approved.isEmpty {
                        Text("No hosts yet. Unknown remote hosts hitting the endpoint will appear here.")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        if !viewModel.pending.isEmpty {
                            pendingSection
                        }
                        if !viewModel.approved.isEmpty {
                            approvedSection
                        }
                    }
                }
    }

    // MARK: - Pending

    @ViewBuilder
    private var pendingSection: some View {
        Text("Pending (\(viewModel.pending.count))")
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.secondary)
        ForEach(viewModel.pending, id: \.ip) { host in
            HStack(spacing: 8) {
                Image(systemName: "clock")
                    .foregroundColor(.orange)
                    .font(.system(size: 11))
                VStack(alignment: .leading, spacing: 1) {
                    Text(host.ip)
                        .font(.system(size: 12).monospacedDigit())
                    if let label = host.label, !label.isEmpty {
                        Text(label)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                    Text("\(host.attemptCount) attempt\(host.attemptCount == 1 ? "" : "s")")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary.opacity(0.7))
                }
                Spacer()
                Button("Approve") { viewModel.approve(ip: host.ip) }
                    .controlSize(.small)
                Button("Deny") { viewModel.deny(ip: host.ip) }
                    .controlSize(.small)
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Approved

    @ViewBuilder
    private var approvedSection: some View {
        if !viewModel.pending.isEmpty {
            Divider().padding(.vertical, 4)
        }
        Text("Approved")
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.secondary)
        ForEach(viewModel.approved, id: \.ip) { host in
            ApprovedHostRow(
                host: host,
                onLabelCommit: { label in viewModel.rename(ip: host.ip, label: label) },
                onRemove: { viewModel.remove(ip: host.ip) }
            )
        }
    }
}

// MARK: - Approved host row

/// One approved-host row with its own local text state so keystrokes don't
/// round-trip through the registry + notification + list reload (which
/// would yank the cursor mid-edit). Commits the label on submit (Enter) or
/// when focus moves away.
private struct ApprovedHostRow: View {
    let host: ClaudeHostRegistry.ApprovedHost
    let onLabelCommit: (String) -> Void
    let onRemove: () -> Void

    @State private var label: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill")
                .foregroundColor(.green)
                .font(.system(size: 11))
            Text(host.ip)
                .font(.system(size: 12).monospacedDigit())
                .frame(width: 140, alignment: .leading)
            TextField("Label (optional)", text: $label)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
                .focused($focused)
                .onSubmit {
                    onLabelCommit(label)
                    focused = false
                }
                .onChange(of: focused) { isFocused in
                    if !isFocused && label != host.label {
                        onLabelCommit(label)
                    }
                }
            Button("Remove") { onRemove() }
                .controlSize(.small)
        }
        .padding(.vertical, 2)
        .onAppear { label = host.label }
    }
}

// MARK: - Hook row

private struct ClaudeHookRow: View {
    let hook: ClaudeHooks.Hook
    let title: String
    let detail: String
    let state: ClaudeHookInstaller.State
    let enabled: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                    status
                }
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            switch state {
            case .notInstalled:
                Button("Install") { ClaudeHookInstaller.shared.install(hook) }.disabled(!enabled)
            case .outdated:
                Button("Update") { ClaudeHookInstaller.shared.install(hook) }.disabled(!enabled)
                Button("Uninstall") { ClaudeHookInstaller.shared.uninstall(hook) }
            case .installed:
                Button("Uninstall") { ClaudeHookInstaller.shared.uninstall(hook) }
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch state {
        case .installed:
            Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                .font(.system(size: 11))
        case .outdated:
            Label("Update available", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
                .font(.system(size: 11))
        case .notInstalled:
            Text("Not installed").font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

// MARK: - View model

class ClaudeSettingsViewModel: ObservableObject {
    private var isLoading = false

    @Published var recapEnabled: Bool = true { didSet { persist(recapEnabled, forKey: "recap.enabled") } }
    @Published var recapReplyByVoice: Bool = true { didSet { persist(recapReplyByVoice, forKey: "recap.replyByVoice") } }
    @Published var recapPreprocessMode: String = "none" { didSet { persist(recapPreprocessMode, forKey: "recap.preprocessMode") } }
    @Published var autoApproveTools: Bool = false { didSet { persist(autoApproveTools, forKey: "claude.autoApproveTools") } }
    @Published var exposeToLan: Bool = false {
        didSet {
            persist(exposeToLan, forKey: "claude.exposeToLan")
            if !isLoading {
                NotificationCenter.default.post(name: .claudeExposeToLanDidChange, object: nil)
            }
        }
    }

    @Published var pending: [ClaudeHostRegistry.PendingHost] = []
    @Published var approved: [ClaudeHostRegistry.ApprovedHost] = []

    private func persist(_ value: Any, forKey key: String) {
        guard !isLoading else { return }
        UserDefaults.standard.set(value, forKey: key)
    }

    func load() {
        isLoading = true
        defer { isLoading = false }
        let defaults = UserDefaults.standard
        recapEnabled = defaults.object(forKey: "recap.enabled") as? Bool ?? true
        recapReplyByVoice = defaults.object(forKey: "recap.replyByVoice") as? Bool ?? true
        recapPreprocessMode = defaults.string(forKey: "recap.preprocessMode") ?? "none"
        autoApproveTools = defaults.bool(forKey: "claude.autoApproveTools")
        exposeToLan = defaults.bool(forKey: "claude.exposeToLan")
    }

    func reloadHosts() {
        pending = ClaudeHostRegistry.shared.pendingHosts.sorted { $0.firstSeen > $1.firstSeen }
        approved = ClaudeHostRegistry.shared.approvedHosts.sorted { $0.approvedAt > $1.approvedAt }
    }

    func approve(ip: String) {
        ClaudeHostRegistry.shared.approve(ip: ip)
        reloadHosts()
    }

    func deny(ip: String) {
        ClaudeHostRegistry.shared.denyPending(ip: ip)
        reloadHosts()
    }

    func remove(ip: String) {
        ClaudeHostRegistry.shared.remove(ip: ip)
        reloadHosts()
    }

    func rename(ip: String, label: String) {
        ClaudeHostRegistry.shared.updateLabel(ip: ip, label: label)
        // Don't reload here — it'd clobber the text field while the user is
        // typing. Notification arrives from the registry; we absorb it.
    }
}
