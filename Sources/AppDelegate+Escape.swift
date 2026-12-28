import AppKit
import SharedModels

/// Escape stops whatever Murmur is doing: a recording, its transcript or cleanup, and
/// recaps waiting to be read. Read Aloud, OpenClaw, Draft Editing and Podcast stop on
/// Escape through their own overlays.
extension AppDelegate {
    /// Keep a dictation cancelled with Escape in History (transcribed in the background, never pasted).
    static let keepCancelledKey = "dictation.keepCancelled"

    func installEscapeHandler() {
        let handle: (NSEvent) -> Void = { [weak self] event in
            guard event.keyCode == 53,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return }
            DispatchQueue.main.async { self?.cancelEverything() }
        }
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: handle)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
            return event
        }
    }

    /// Escape, or a click on the small recording indicator.
    func cancelEverything() {
        // Answers to Read Aloud or a podcast aren't dictations; those are only cancelled.
        let isDictation = !podcastInterruptActive && !readAloudInterruptActive && !draftEditInterruptActive
        let keep = isDictation && UserDefaults.standard.bool(forKey: Self.keepCancelledKey)
        let app = sttPushToTalkTargetApp ?? NSWorkspace.shared.frontmostApplication
        if audioManager.cancelWithEscape(keepInHistory: keep) {
            keptDictationApp = keep ? app : nil
        }

        if let refinement = activeRefinement {
            NSLog("Dictation: cancelled with Escape during cleanup")
            escapedRefinement = refinement
            audioOverlay?.dismiss()
            stopTranscriptionIndicator()
        }

        if !recapQueue.isEmpty || recapPreprocessingCount > 0 {
            NSLog("Recap: Escape dropped \(recapQueue.count) queued and \(recapPreprocessingCount) preparing")
            recapQueue.removeAll()
            recapGeneration &+= 1
            recapPreprocessingCount = 0
            pendingAutoRecordAfterReadAloud = false
            if readAloudManager == nil { stopProcessingAnimation() }
        }
    }

    func cancelledTranscriptionDidComplete(text: String, audioDurationSeconds: Double) {
        let app = keptDictationApp
        keptDictationApp = nil
        let spoken = PersonalDictionary.applyWords(Self.withoutFillersAndTakeBacks(text), entries: PersonalDictionaryStore.shared.entries)
        guard !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        NSLog("Dictation: cancelled one kept in History (\(spoken.count) characters)")
        TranscriptionHistory.shared.addDictationEntry(text: spoken, rawText: text, app: app,
                                                      durationSeconds: audioDurationSeconds, modeName: nil)
    }
}
