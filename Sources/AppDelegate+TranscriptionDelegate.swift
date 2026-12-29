import Cocoa
import SwiftUI
import KeyboardShortcuts
import AVFoundation
import WhisperKit
import SharedModels
import Combine
import ApplicationServices
import Foundation
import ServiceManagement
import UniformTypeIdentifiers

extension AppDelegate {
    func showTranscriptionNotification(_ text: String) {
        // Without Accessibility permission the synthesized Cmd+V silently
        // no-ops — don't claim "complete/pasted" when the paste can't have
        // happened.
        if AXIsProcessTrusted() {
            AppNotifier.notify(title: "Transcription Complete", body: text)
        } else {
            AppNotifier.notify(
                title: "Transcribed, but couldn't paste",
                body: "Murmur needs Accessibility permission to paste. Text is in the history (Cmd+Opt+A)."
            )
        }
    }
    
    func showTranscriptionError(_ message: String) {
        AppNotifier.notify(title: "Transcription Error", body: message)
    }

    // MARK: - AudioTranscriptionManagerDelegate
    
    var useCursorAnchoredOverlay: Bool {
        UserDefaults.standard.bool(forKey: "ptt.cursorAnchoredOverlay")
    }

    func audioLevelDidUpdate(db: Float) {
        AudioLevelMonitor.shared.update(db: db)
        updateStatusBarWithLevel(db: db)
        let isVoice = db > Self.sttVoiceDetectionThresholdDb
        // Cancel the recap dead-start timeout as soon as the user starts
        // speaking. Threshold is well above ambient but below normal speech.
        if sttSilenceTimeoutTimer != nil && isVoice {
            print("STT PTT: voice detected (db=\(String(format: "%.1f", db))) — disarming dead-start timeout")
            sttSilenceTimeoutTimer?.invalidate()
            sttSilenceTimeoutTimer = nil
        }
        // General per-utterance auto-stop: once any voice has been captured,
        // arm/reset a silence countdown. Recording stops + transcribes after
        // N seconds without voice. No-op when the setting is off.
        if audioManager.isRecording && !bluetoothWarmingUp {
            if isVoice {
                sttHasCapturedVoice = true
                armUtteranceSilenceTimerIfEnabled()
            }
        }
        // Level updates trail a cancelled recording by a few buffers; they must not bring
        // the overlay back.
        if audioManager.isRecording && !podcastInterruptActive && !readAloudInterruptActive && !draftEditInterruptActive {
            if useCursorAnchoredOverlay {
                audioOverlay?.dismiss()
                if cursorAnchoredOverlay == nil {
                    cursorAnchoredOverlay = CursorAnchoredOverlayWindow()
                    cursorAnchoredOverlay?.viewModel.onCancel = { [weak self] in self?.cancelEverything() }
                }
                cursorAnchoredOverlay?.show(fallbackWindow: sttPushToTalkTargetWindow)
            } else {
                cursorAnchoredOverlay?.dismiss()
                let overlay = ensureAudioOverlay()
                overlay.viewModel.populateTargetOnce(
                    icon: sttPushToTalkTargetApp?.icon,
                    name: sttPushToTalkTargetApp?.localizedName,
                    windowDetail: Self.targetWindowDetail(for: sttPushToTalkTargetWindow)
                )
                // Don't downgrade .listening → .connecting if a stray audio
                // buffer arrives while bluetoothWarmingUp is still true.
                if overlay.viewModel.state != .listening {
                    overlay.show(state: bluetoothWarmingUp ? .connecting : .listening)
                }
            }
        }
    }

    func liveTranscriptDidUpdate(_ text: String) {
        audioOverlay?.viewModel.liveText = text
    }

    func transcriptionDidStart() {
        startTranscriptionIndicator()
        if !podcastInterruptActive && !readAloudInterruptActive && !draftEditInterruptActive {
            cursorAnchoredOverlay?.dismiss()
            ensureAudioOverlay().show(state: .transcribing)
        }
    }

    func transcriptionDidComplete(text: String, audioDurationSeconds: Double) {
        stopTranscriptionIndicator()
        audioOverlay?.dismiss()
        cursorAnchoredOverlay?.dismiss()

        // Spoken questions and edit instructions go to history as plain transcripts;
        // dictations are recorded below, once the final text is known.
        if draftEditInterruptActive || readAloudInterruptActive || podcastInterruptActive {
            TranscriptionHistory.shared.addEntry(text)
        }

        if commandSession != nil {
            handleCommand(instruction: text)
            return
        }

        // Route to draft editing interrupt if active
        if draftEditInterruptActive {
            draftEditInterruptActive = false
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                print("DraftEdit interrupt: no speech detected, resuming")
                draftEditingManager?.cancelEditInterrupt()
                return
            }
            print("DraftEdit interrupt: transcribed instruction: \"\(text)\"")
            draftEditingManager?.applyEdit(instruction: text)
            draftEditingOverlay?.updateState(.processingEdit)
            return
        }

        // Route to read-aloud interrupt if active
        if readAloudInterruptActive {
            readAloudInterruptActive = false
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                print("ReadAloud interrupt: no speech detected, resuming")
                readAloudManager?.cancelInterrupt()
                return
            }
            print("ReadAloud interrupt: transcribed question: \"\(text)\"")
            readAloudOverlay?.showPendingQuestion(text)
            if readAloudManager?.state == .awaitingResume {
                readAloudManager?.handleResumeInput(text: text)
            } else {
                readAloudManager?.sendQuestion(question: text)
            }
            readAloudOverlay?.updateState(.processingQuestion)
            return
        }

        // Route to podcast interrupt if active
        if podcastInterruptActive {
            podcastInterruptActive = false
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // No speech detected — cancel interrupt and resume playback
                print("Podcast interrupt: no speech detected, resuming playback")
                podcastManager?.cancelInterrupt()
                return
            }
            print("Podcast interrupt: transcribed question: \"\(text)\"")
            podcastManager?.sendInterrupt(question: text)
            podcastOverlay?.updateState(.processingInterrupt)
            return
        }

        let globalSendReturn = sttPushToTalkActive && (UserDefaults.standard.object(forKey: "ptt.stt.sendReturn") as? Bool ?? true)
        let promptRefinementEnabled = UserDefaults.standard.bool(forKey: "ptt.stt.promptRefinement")
        let targetApp = sttPushToTalkTargetApp
        let targetWindow = sttPushToTalkTargetWindow
        let targetRexPane = sttPushToTalkTargetRexPane
        let targetHost = targetApp == nil ? nil : sttPushToTalkTargetHost
        let returnOverride = sttPushToTalkActive ? sttReturnOverride : nil
        sttReturnOverride = nil
        let modeOverride = sttModeOverride
        sttModeOverride = nil
        let context = sttContext
        sttContext = nil
        sttPushToTalkActive = false
        sttPushToTalkStartTime = nil
        sttPushToTalkTargetApp = nil
        sttPushToTalkTargetWindow = nil
        sttPushToTalkTargetRexPane = nil
        sttPushToTalkTargetHost = nil
        bluetoothWarmingUp = false
        sttAutoRecordAfterRecap = false
        sttSilenceTimeoutTimer?.invalidate()
        sttSilenceTimeoutTimer = nil
        cancelUtteranceSilenceTimer()
        sttHasCapturedVoice = false

        // "Scratch that" drops the sentence before it, without needing the LLM.
        let dictionary = PersonalDictionaryStore.shared.entries
        let spoken = PersonalDictionary.applyWords(Self.withoutFillersAndTakeBacks(text), entries: dictionary)
        if spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !text.isEmpty {
            print("Dictation: only filler sounds or taken back with \"scratch that\" — nothing to paste")
            drainRecapQueueIfIdle()
            return
        }

        // Without a pinned target (Cmd+Opt+C), the text lands in whatever is in front.
        let destinationApp = targetApp ?? NSWorkspace.shared.frontmostApplication
        let store = DictationModeStore.shared
        let mode: DictationMode?
        switch modeOverride {
        case .mode(let id)?: mode = store.modes.first { $0.id == id }
        case .noMode?: mode = nil
        case nil: mode = store.match(bundleID: destinationApp?.bundleIdentifier, host: targetHost)
        }
        let dictation = Dictation(
            raw: text,
            spoken: spoken,
            durationSeconds: audioDurationSeconds,
            mode: mode,
            targetApp: targetApp,
            destinationApp: destinationApp,
            targetWindow: targetWindow,
            rexPane: targetRexPane,
            sendReturn: returnOverride ?? (mode?.autoEnter ?? .inherit).resolve(global: globalSendReturn)
        )
        if let mode { print("Dictation mode: \(mode.name) (app=\(destinationApp?.bundleIdentifier ?? "-"), host=\(targetHost ?? "-"))") }

        let translateTo = DictationPrompt.translationTarget(
            mode: mode, global: UserDefaults.standard.string(forKey: Self.translateToKey) ?? "")
        // A matching mode or a translation always goes through the LLM; otherwise the old opt-in
        // cleanup for long recordings.
        if mode != nil || translateTo != nil || (promptRefinementEnabled && audioDurationSeconds > 5.0) {
            refineAndDeliver(dictation, translating: translateTo, model: mode?.llmModel, system: DictationPrompt.system(
                mode: mode, userInstructions: store.userInstructions, aboutMe: store.aboutMe,
                vocabulary: PersonalDictionary.vocabulary(dictionary), translateTo: translateTo, context: context
            ))
        } else {
            deliver(dictation, finalText: spoken)
        }
    }

    static let backtrackKey = "dictation.backtrack"
    static let removeFillersKey = "dictation.removeFillers"

    /// The transcript after "scratch that" and with um/uh/ähm removed, each if turned on.
    static func withoutFillersAndTakeBacks(_ text: String) -> String {
        let defaults = UserDefaults.standard
        let backtracked = defaults.object(forKey: backtrackKey) as? Bool ?? true ? Backtrack.apply(text) : text
        return defaults.object(forKey: removeFillersKey) as? Bool ?? true ? FillerWords.remove(backtracked) : backtracked
    }
    static let translateToKey = "dictation.translateTo"

    /// Everything about one finished dictation that delivery and history need.
    struct Dictation {
        /// What the speech model heard.
        let raw: String
        /// `raw` after "scratch that"; what cleanup and paste start from.
        let spoken: String
        let durationSeconds: Double
        let mode: DictationMode?
        let targetApp: NSRunningApplication?
        let destinationApp: NSRunningApplication?
        let targetWindow: AXUIElement?
        /// Set when the text goes into a Rex pane, typed in the background.
        let rexPane: RexPane?
        let sendReturn: Bool
    }

    /// Types into the Rex pane without bringing it forward; pastes the usual way if Rex
    /// refuses. If Rex is in front, it shows the pane so the text is in view.
    private func typeIntoRexPane(_ text: String, pane: RexPane, d: Dictation) {
        let rexInFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == RexBridge.bundleID
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let typed = RexBridge.type(text, into: pane, pressReturn: d.sendReturn)
            if typed && rexInFront { RexBridge.show(pane) }
            DispatchQueue.main.async {
                guard let self else { return }
                if typed {
                    NSLog("Dictation: typed into Rex pane \(Self.rexPaneDetail(pane)) in the background")
                } else {
                    NSLog("Dictation: Rex refused, pasting instead")
                    self.pasteTextIntoApp(text, targetApp: d.targetApp, targetWindow: d.targetWindow, shouldSendReturn: d.sendReturn)
                }
            }
        }
    }

    private func deliver(_ d: Dictation, finalText cleaned: String) {
        // Snippets last, so the cleanup can't reword the inserted text.
        let finalText = PersonalDictionary.applySnippets(cleaned, entries: PersonalDictionaryStore.shared.entries)
        audioOverlay?.dismiss()
        if let pane = d.rexPane {
            typeIntoRexPane(finalText, pane: pane, d: d)
        } else {
            pasteTextIntoApp(finalText, targetApp: d.targetApp, targetWindow: d.targetWindow, shouldSendReturn: d.sendReturn)
        }
        showTranscriptionNotification(finalText)
        // A sent message is gone from the field; only unsent text can be corrected and learned from.
        if !d.sendReturn { CorrectionWatcher.watch(pasted: finalText, in: d.targetApp ?? d.destinationApp) }
        TranscriptionHistory.shared.addDictationEntry(
            text: finalText, rawText: d.raw, app: d.destinationApp,
            durationSeconds: d.durationSeconds, modeName: d.mode?.name
        )
        drainRecapQueueIfIdle()
    }

    // MARK: - Prompt Refinement

    private func refineAndDeliver(_ d: Dictation, translating language: String? = nil, model: String? = nil, system: String) {
        audioOverlay?.show(state: .refining)
        let id = UUID()
        activeRefinement = id
        Task {
            let cleaned = await refined(d.spoken, user: DictationPrompt.user(transcript: d.spoken), model: model, system: system)
            let result: String?
            if let draft = cleaned, let skill = d.mode?.skill, skill.checkScript != nil {
                result = await checkedAndRevised(draft, skill: skill, model: model, system: system)
            } else {
                result = cleaned
            }
            await MainActor.run {
                if self.activeRefinement == id { self.activeRefinement = nil }
                if self.escapedRefinement == id {
                    self.escapedRefinement = nil
                    if UserDefaults.standard.bool(forKey: Self.keepCancelledKey) {
                        TranscriptionHistory.shared.addDictationEntry(
                            text: result ?? d.spoken, rawText: d.raw, app: d.destinationApp,
                            durationSeconds: d.durationSeconds, modeName: d.mode?.name)
                    }
                    self.drainRecapQueueIfIdle()
                    return
                }
                if result == nil, let language {
                    AppNotifier.notify(title: "Couldn't translate into \(language)",
                                       body: "The LLM didn't answer, so the original text was pasted. Check the LLM in Settings → Accounts.")
                }
                self.deliver(d, finalText: result ?? d.spoken)
            }
        }
    }

    /// Runs the mode skill's checker on the draft; on findings the LLM gets one round to fix
    /// them. Any failure keeps the draft, so a broken script never costs the dictation.
    private func checkedAndRevised(_ draft: String, skill: ModeSkill, model: String?, system: String) async -> String {
        let name = URL(fileURLWithPath: skill.folder).lastPathComponent
        switch await SkillCheck.run(skill, draft: draft) {
        case .clean:
            print("Skill \(name): check found nothing")
            return draft
        case .findings(let findings):
            print("Skill \(name): check found \(findings.split(separator: "\n").count) line(s) — revising")
            return await refined(draft, user: SkillPrompt.revision(draft: draft, findings: findings),
                                 model: model, system: system) ?? draft
        case .failed(let reason):
            print("Skill \(name): check failed (\(reason)) — keeping the draft")
            return draft
        }
    }

    /// The LLM's answer to `user` (the cleanup of `raw`, or a revision of it), or nil if it
    /// failed, timed out or came back empty.
    private func refined(_ raw: String, user: String, model: String?, system: String) async -> String? {
        do {
            // Bound the wait. A black-holed LLM endpoint (host asleep,
            // dropped VPN) otherwise leaves the dictation suspended forever:
            // the overlay stays on "refining", the recap queue never
            // drains, and the transcription is lost.
            let output = try await Self.withTimeout(seconds: Self.promptRefinementTimeout) {
                let client = (model?.isEmpty ?? true) ? self.promptRefinementClient : LLMClient(model: model)
                return try await client.chat(system: system, user: user)
            }
            let result = output.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.isEmpty {
                print("Prompt refinement returned empty — using original")
                return nil
            }
            print("Prompt refinement: \"\(raw)\" → \"\(result)\"")
            return result
        } catch RefinementError.timedOut {
            print("Prompt refinement timed out — using original")
            NotificationCenter.default.post(name: LLMClient.didFail, object: nil, userInfo: [
                "message": "The LLM didn't answer within \(Int(Self.promptRefinementTimeout)) seconds."])
            return nil
        } catch {
            print("Prompt refinement failed: \(error.localizedDescription) — using original")
            return nil
        }
    }

    /// Upper bound for the cleanup round-trip. Long enough for a local model
    /// on a cold cache, short enough that the user gets their raw text back
    /// instead of a stuck overlay.
    private static let promptRefinementTimeout: TimeInterval = 15

    enum RefinementError: Error { case timedOut }

    /// Run `work`, throwing `RefinementError.timedOut` if it outlives the
    /// deadline. The losing child is cancelled when the group is torn down.
    private static func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw RefinementError.timedOut
            }
            guard let first = try await group.next() else { throw RefinementError.timedOut }
            group.cancelAll()
            return first
        }
    }


    func transcriptionDidFail(error: String) {
        endCommandSession()
        let wasPodcastInterrupt = podcastInterruptActive
        let wasReadAloudInterrupt = readAloudInterruptActive
        let wasDraftEditInterrupt = draftEditInterruptActive
        if draftEditInterruptActive {
            draftEditInterruptActive = false
            draftEditingManager?.cancelEditInterrupt()
        }
        if readAloudInterruptActive {
            readAloudInterruptActive = false
            readAloudManager?.cancelInterrupt()
        }
        if podcastInterruptActive {
            podcastInterruptActive = false
            podcastManager?.cancelInterrupt()
        }
        sttPushToTalkActive = false
        sttPushToTalkStartTime = nil
        sttPushToTalkTargetApp = nil
        sttPushToTalkTargetWindow = nil
        sttPushToTalkTargetRexPane = nil
        bluetoothWarmingUp = false
        sttSilenceTimeoutTimer?.invalidate()
        sttSilenceTimeoutTimer = nil
        cancelUtteranceSilenceTimer()
        sttHasCapturedVoice = false
        stopTranscriptionIndicator()
        cursorAnchoredOverlay?.dismiss()
        if !wasPodcastInterrupt && !wasReadAloudInterrupt && !wasDraftEditInterrupt {
            ensureAudioOverlay().showError(error)
        }
        showTranscriptionError(error)

        recapTargetApp = nil
        recapTargetWindow = nil
        recapTargetRexPane = nil
        pendingAutoRecordAfterReadAloud = false
        drainRecapQueueIfIdle()
    }

    func recordingWasCancelled() {
        endCommandSession()
        if draftEditInterruptActive {
            draftEditInterruptActive = false
            draftEditingManager?.cancelEditInterrupt()
        }
        if readAloudInterruptActive {
            readAloudInterruptActive = false
            readAloudManager?.cancelInterrupt()
        }
        if podcastInterruptActive {
            podcastInterruptActive = false
            podcastManager?.cancelInterrupt()
        }
        sttPushToTalkActive = false
        sttPushToTalkStartTime = nil
        sttPushToTalkTargetApp = nil
        sttPushToTalkTargetWindow = nil
        sttPushToTalkTargetRexPane = nil
        bluetoothWarmingUp = false
        sttAutoRecordAfterRecap = false
        sttSilenceTimeoutTimer?.invalidate()
        sttSilenceTimeoutTimer = nil
        cancelUtteranceSilenceTimer()
        sttHasCapturedVoice = false
        // A hands-free recording is over too; the next press starts a new one.
        resetRightOptionState()
        // Ensure any processing indicator is stopped
        stopTranscriptionIndicator()
        audioOverlay?.dismiss()
        cursorAnchoredOverlay?.dismiss()
        // Reset the status bar icon
        if let button = statusItem.button {
            button.image = defaultWaveformImage()
            button.title = ""
        }

        // Show notification
        AppNotifier.notify(title: "Recording Cancelled", body: "Recording was cancelled")

        // If the cancel came from the STT overlay's X button or an interrupt
        // tail, the recap session tied to this recording is done. Let the
        // next queued recap proceed.
        recapTargetApp = nil
        recapTargetWindow = nil
        recapTargetRexPane = nil
        pendingAutoRecordAfterReadAloud = false
        drainRecapQueueIfIdle()
    }

    func recordingWasSkippedDueToSilence() {
        endCommandSession()
        if draftEditInterruptActive {
            draftEditInterruptActive = false
            draftEditingManager?.cancelEditInterrupt()
        }
        if readAloudInterruptActive {
            readAloudInterruptActive = false
            readAloudManager?.cancelInterrupt()
        }
        if podcastInterruptActive {
            podcastInterruptActive = false
            podcastManager?.cancelInterrupt()
        }
        let wasAutoRecord = sttAutoRecordAfterRecap
        sttPushToTalkActive = false
        sttPushToTalkStartTime = nil
        sttPushToTalkTargetApp = nil
        sttPushToTalkTargetWindow = nil
        sttPushToTalkTargetRexPane = nil
        bluetoothWarmingUp = false
        sttAutoRecordAfterRecap = false
        sttSilenceTimeoutTimer?.invalidate()
        sttSilenceTimeoutTimer = nil
        cancelUtteranceSilenceTimer()
        sttHasCapturedVoice = false
        // Ensure any processing indicator is stopped
        stopTranscriptionIndicator()
        audioOverlay?.dismiss()
        cursorAnchoredOverlay?.dismiss()
        // Reset the status bar icon
        if let button = statusItem.button {
            button.image = defaultWaveformImage()
            button.title = ""
        }

        // Optionally show a subtle notification. Suppress during auto-record
        // after recap — silent reply is the expected, common case and the
        // "Audio was too quiet" alert is visual noise there. Queue drain
        // still runs below so the next recap can proceed.
        if !wasAutoRecord {
            AppNotifier.notify(title: "Recording Skipped", body: "Audio was too quiet to transcribe")
        }

        recapTargetApp = nil
        recapTargetWindow = nil
        recapTargetRexPane = nil
        pendingAutoRecordAfterReadAloud = false
        drainRecapQueueIfIdle()
    }
}
