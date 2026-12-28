import Foundation
import SharedModels

/// Whether the LLM from Settings → Accounts answers, from every chat Murmur makes.
///
/// Features fall back quietly when the LLM fails (dictations are pasted without
/// cleanup), so a retired model went unnoticed for weeks. This turns failures into
/// a notification: on the first one, then at most every 30 minutes while it lasts.
@MainActor
final class LLMHealth: ObservableObject {
    static let shared = LLMHealth()

    /// The latest failure, cleared by the next chat that works.
    @Published private(set) var failure: String?
    private var lastNotified: Date?
    private static let renotifyAfter: TimeInterval = 30 * 60

    func start() {
        NotificationCenter.default.addObserver(forName: LLMClient.didFail, object: nil, queue: .main) { note in
            let message = note.userInfo?["message"] as? String ?? "The LLM didn't answer."
            MainActor.assumeIsolated { LLMHealth.shared.recordFailure(message) }
        }
        NotificationCenter.default.addObserver(forName: LLMClient.didSucceed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { LLMHealth.shared.recordSuccess() }
        }
    }

    func recordFailure(_ message: String) {
        let isNew = failure != message
        failure = message
        if isNew || lastNotified.map({ Date().timeIntervalSince($0) > Self.renotifyAfter }) ?? true {
            lastNotified = Date()
            AppNotifier.notify(
                title: "The LLM isn't answering",
                body: "\(message) Until it's fixed, dictations are pasted without cleanup and translation, and recaps aren't summarized.")
        }
    }

    func recordSuccess() {
        failure = nil
        lastNotified = nil
    }
}
