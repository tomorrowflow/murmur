import AppKit
import ApplicationServices
import KeyboardShortcuts
import SharedModels

/// One command-mode request: the app and window to paste into, and the text selected there.
struct CommandSession {
    let targetApp: NSRunningApplication?
    let targetWindow: AXUIElement?
    var selection: String?
    /// True once started by a quick tap: the next press stops it.
    var handsFree = false
}

/// Command mode (Cmd+Opt+E): select text anywhere, speak an instruction ("make this friendlier",
/// "turn into bullet points"), and the LLM's result replaces the selection. With nothing selected,
/// the result is written at the cursor.
extension AppDelegate {
    private static let commandTapMax: TimeInterval = 0.4

    func setupCommandModeShortcut() {
        if KeyboardShortcuts.getShortcut(for: .commandMode) == nil {
            KeyboardShortcuts.setShortcut(.init(.e, modifiers: [.command, .option]), for: .commandMode)
        }
        KeyboardShortcuts.onKeyDown(for: .commandMode) { [weak self] in self?.commandKeyDown() }
        KeyboardShortcuts.onKeyUp(for: .commandMode) { [weak self] in self?.commandKeyUp() }
    }

    private func commandKeyDown() {
        if let session = commandSession, session.handsFree, audioManager.isRecording {
            stopCommandRecording()
            return
        }
        guard commandSession == nil, !audioManager.isRecording else { return }
        commandKeyDownAt = ProcessInfo.processInfo.systemUptime
        startCommandRecording()
    }

    private func commandKeyUp() {
        guard let down = commandKeyDownAt, commandSession != nil else { return }
        commandKeyDownAt = nil
        if ProcessInfo.processInfo.systemUptime - down < Self.commandTapMax {
            commandSession?.handsFree = true   // a tap: keep listening until the next press
        } else {
            stopCommandRecording()
        }
    }

    private func startCommandRecording() {
        let app = NSWorkspace.shared.frontmostApplication
        let window = app.flatMap { AXSafe.focusedWindow(pid: $0.processIdentifier) }
        // Accessibility only here: a simulated Cmd+C while Cmd+Opt are held would trigger Cmd+Opt+C.
        commandSession = CommandSession(targetApp: app, targetWindow: window, selection: getSelectedTextViaAccessibility())
        print("Command mode: started in \(app?.localizedName ?? "?") with \(commandSession?.selection?.count ?? 0) selected chars")
        let overlay = ensureAudioOverlay()
        overlay.viewModel.commandMode = true
        overlay.viewModel.populateTargetOnce(icon: app?.icon, name: app?.localizedName,
                                             windowDetail: Self.targetWindowDetail(for: window))
        overlay.show(state: .listening)
        PTTTonePlayer.shared.playStartTone()
        DispatchQueue.main.asyncAfter(deadline: .now() + PTTTonePlayer.shared.startToneDelayBeforeRecording()) { [weak self] in
            guard let self, self.commandSession != nil, !self.audioManager.isRecording else { return }
            self.audioManager.startRecording()
        }
    }

    private func stopCommandRecording() {
        guard audioManager.isRecording else {
            // Released before the mic started: nothing was said.
            endCommandSession()
            audioOverlay?.dismiss()
            return
        }
        PTTTonePlayer.shared.playStopTone()
        audioManager.stopRecording()
    }

    func endCommandSession() {
        commandSession = nil
        commandKeyDownAt = nil
        audioOverlay?.viewModel.commandMode = false
    }

    /// Called from transcriptionDidComplete while a command session is active.
    func handleCommand(instruction: String) {
        guard var session = commandSession else { return }
        endCommandSession()
        let spoken = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { audioOverlay?.dismiss(); return }

        // Apps that don't expose their selection over Accessibility: copy it now that the
        // hotkey is released, and put the clipboard back afterwards.
        if session.selection == nil {
            let saved = NSPasteboard.general.string(forType: .string)
            session.selection = getSelectedTextViaCopy()
            if session.selection != nil {
                NSPasteboard.general.clearContents()
                if let saved { NSPasteboard.general.setString(saved, forType: .string) }
            }
        }

        audioOverlay?.show(state: .refining)
        let client = promptRefinementClient
        Task { @MainActor in
            do {
                let output = try await client.chat(system: CommandPrompt.system,
                                                   user: CommandPrompt.user(instruction: spoken, selection: session.selection))
                let result = output.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !result.isEmpty else { throw CocoaError(.featureUnsupported) }
                self.audioOverlay?.dismiss()
                self.pasteTextIntoApp(result, targetApp: session.targetApp, targetWindow: session.targetWindow, shouldSendReturn: false)
                TranscriptionHistory.shared.addEntry("Q: \(spoken)\nA: \(result)")
                print("Command mode: \"\(spoken)\" → \(result.count) chars")
            } catch {
                self.audioOverlay?.showError("Command failed: the LLM didn't answer")
                AppNotifier.notify(title: "Command failed",
                                   body: "\u{201C}\(spoken)\u{201D}: the LLM didn't answer (\(error.localizedDescription)). Check the model in Read Aloud settings.")
            }
        }
    }
}
