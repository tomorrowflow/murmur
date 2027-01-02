import Foundation
import SharedModels

/// Learns misheard words from dictated messages with an LLM and puts them in the dictionary's
/// inbox (the Suggestions), where the user adds or dismisses them. Messages come from Murmur's
/// history, from .jsonl files (scripts/collect-dictations.py, another Murmur's History export) and
/// from the Claude Code hook. Used on the main thread.
@MainActor
final class DictionaryLearner: ObservableObject {
    static let shared = DictionaryLearner()

    enum Status: Equatable {
        case idle
        case running(done: Int, of: Int)
        case finished(String)
        case failed(String)
    }
    @Published private(set) var status: Status = .idle
    /// Hook messages waiting to be learned from.
    @Published private(set) var queuedCount = 0

    static let providerKey = "dictionary.learningProvider"
    /// Claude when an API key is set, otherwise the server from Settings → Accounts.
    static var provider: LLMProvider {
        if let raw = UserDefaults.standard.string(forKey: providerKey), let chosen = LLMProvider(rawValue: raw) { return chosen }
        return LLMClient.isClaudeConfigured ? .claude : .server
    }

    /// One request holds about this many characters of messages (about 15,000 tokens).
    private static let batchCharacters = 60_000
    /// Learning from the hook starts once this many messages are waiting.
    private static let hookBatchSize = 20

    private var isRunning: Bool { if case .running = status { return true }; return false }

    // MARK: - Sources

    /// Murmur's own dictations as records.
    static func historyRecords() -> [DictationRecord] {
        let formatter = ISO8601DateFormatter()
        return TranscriptionHistory.shared.getEntries()
            .filter { $0.kind == .transcript && DictationRecords.isSpoken($0.text) }
            .sorted { $0.timestamp < $1.timestamp }
            .map { entry in
                DictationRecord(source: "murmur", time: formatter.string(from: entry.timestamp), text: entry.text,
                                raw: entry.rawText, app: entry.sourceAppName)
            }
    }

    func learnFromHistory() {
        learn(Self.historyRecords(), source: "History")
    }

    func learn(fromFiles urls: [URL]) {
        var records: [DictationRecord] = []
        for url in urls {
            guard let data = try? Data(contentsOf: url) else { continue }
            records += DictationRecords.read(data)
        }
        let name = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files"
        guard !records.isEmpty else {
            status = .failed("No messages found in \(name). Use a .jsonl file from collect-dictations.py or History → Export for Dictionary.")
            return
        }
        learn(records, source: name)
    }

    // MARK: - Learning

    /// Sends the records in batches and offers what comes back. Each batch also gets the current
    /// dictionary, so the LLM extends it instead of repeating it.
    func learn(_ records: [DictationRecord], source: String, completion: ((Bool) -> Void)? = nil) {
        guard !isRunning else { completion?(false); return }
        let unique = Self.deduplicated(records)
        let batches = DictationRecords.batches(unique, maxCharacters: Self.batchCharacters)
        guard !batches.isEmpty else {
            status = .finished("Nothing to learn from.")
            completion?(true)
            return
        }
        let client = LLMClient(provider: Self.provider)
        status = .running(done: 0, of: batches.count)
        NSLog("Dictionary: learning from \(unique.count) messages (\(source)) in \(batches.count) requests with \(Self.provider.rawValue)")
        Task {
            var offered = 0
            var failure: String?
            for (i, batch) in batches.enumerated() {
                let dictionary = DictionaryCSV.write(DictionaryCSV.terms(from: PersonalDictionaryStore.shared.entries))
                do {
                    let answer = try await client.chat(
                        system: DictionaryLearningPrompt.system,
                        user: DictionaryLearningPrompt.user(records: batch, dictionaryCSV: dictionary),
                        maxTokens: 16_000)
                    guard let csv = DictionaryLearningPrompt.csv(in: answer) else {
                        NSLog("Dictionary: batch \(i + 1) answered without a CSV")
                        continue
                    }
                    let terms = try DictionaryCSV.read(csv)
                    offered += PersonalDictionaryStore.shared.offer(terms, source: source, foundIn: batch).count
                } catch {
                    failure = error.localizedDescription
                    NSLog("Dictionary: learning stopped at batch \(i + 1): \(error)")
                    break
                }
                status = .running(done: i + 1, of: batches.count)
            }
            if let failure {
                status = .failed("Stopped: \(failure)" + (offered > 0 ? " \(offered) suggestions were added first." : ""))
            } else {
                status = .finished(offered == 0 ? "No new misheard words found." : "\(offered) new suggestions to review.")
                if offered > 0 {
                    AppNotifier.notify(title: "\(offered) dictionary suggestions",
                                       body: "Learned from \(source). Review them in Murmur Settings → Dictionary.")
                }
            }
            completion?(failure == nil)
        }
    }

    /// Resumed sessions and several sources repeat messages.
    static func deduplicated(_ records: [DictationRecord]) -> [DictationRecord] {
        var seen = Set<String>()
        return records.filter { seen.insert($0.text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")).inserted }
    }

    // MARK: - Tidy up

    /// Lets the LLM fold duplicate words; returns the words it proposes, for the user to confirm.
    func tidyProposal() async throws -> [DictionaryEntry] {
        let words = PersonalDictionaryStore.shared.entries
        let csv = DictionaryCSV.write(DictionaryCSV.terms(from: words))
        let answer = try await LLMClient(provider: Self.provider).chat(
            system: DictionaryLearningPrompt.system,
            user: DictionaryLearningPrompt.tidyInstructions + "\n\n<file name=\"dictionary.csv\">\n" + String(decoding: csv, as: UTF8.self) + "</file>\n",
            maxTokens: 16_000)
        guard let tidied = DictionaryLearningPrompt.csv(in: answer) else { throw TidyError.noCSV }
        let terms = try DictionaryCSV.read(tidied)
        guard !terms.isEmpty else { throw TidyError.noCSV }
        // Words the CSV can't carry (spellings whishper refuses) stay as they are.
        var result = DictionaryCSV.merge(terms, into: []).entries
        let kept = Set(result.map { DictionaryCSV.key($0.spoken) }.filter { !$0.isEmpty })
        let exported = Set(DictionaryCSV.terms(from: words).flatMap(\.soundsLike).map(DictionaryCSV.key))
        result += words.filter { $0.kind == .word && !$0.spoken.isEmpty
            && !exported.contains(DictionaryCSV.key($0.spoken)) && !kept.contains(DictionaryCSV.key($0.spoken)) }
        return result
    }

    enum TidyError: LocalizedError {
        case noCSV
        var errorDescription: String? { "The LLM didn't answer with a dictionary." }
    }

    // MARK: - Claude Code hook

    /// Prompts waiting for Claude's answer, by session.
    private var pendingPrompts: [String: String] = [:]
    private static let queueURL = PersonalDictionaryStore.fileURL.deletingLastPathComponent()
        .appendingPathComponent("dictionary-learning-queue.jsonl")
    private lazy var queue: [DictationRecord] = {
        let records = (try? Data(contentsOf: Self.queueURL)).map(DictationRecords.read) ?? []
        queuedCount = records.count
        return records
    }()

    /// A Claude Code hook event: UserPromptSubmit holds the prompt, Stop holds Claude's last message.
    func hookEvent(_ event: String, session: String, prompt: String?, lastAssistantMessage: String?) {
        switch event {
        case "UserPromptSubmit":
            guard let prompt, DictationRecords.isSpoken(prompt),
                  let dictated = recentDictation(matching: prompt) else {
                pendingPrompts[session] = nil
                return
            }
            // Words changed by hand before sending are corrections on their own, no LLM needed.
            let corrections = CorrectionFinder.corrections(pasted: dictated.text, field: prompt)
            if !corrections.isEmpty, CorrectionWatcher.isEnabled {
                PersonalDictionaryStore.shared.offer(corrections, appName: "Claude Code", dictated: dictated.text)
            }
            pendingPrompts[session] = prompt
        case "Stop":
            guard let prompt = pendingPrompts.removeValue(forKey: session) else { return }
            let reply = lastAssistantMessage.map { String($0.prefix(DictationRecords.replyLimit)) }
            queue.append(DictationRecord(source: "claude-code-hook", time: ISO8601DateFormatter().string(from: Date()),
                                         text: prompt, reply: reply))
            saveQueue()
            if queue.count >= Self.hookBatchSize { learnFromQueue() }
        default:
            break
        }
    }

    func learnFromQueue() {
        let batch = queue
        guard !batch.isEmpty, !isRunning else { return }
        learn(batch, source: "Claude Code") { [weak self] succeeded in
            guard let self, succeeded else { return }
            self.queue.removeFirst(min(batch.count, self.queue.count))
            self.saveQueue()
        }
    }

    private func saveQueue() {
        queuedCount = queue.count
        try? FileManager.default.createDirectory(at: Self.queueURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? DictationRecords.jsonl(queue).write(to: Self.queueURL, options: .atomic)
    }

    /// The dictation from the last two hours that this prompt was made from, if any. Typed
    /// prompts have no speech errors and aren't worth sending.
    private func recentDictation(matching prompt: String) -> TranscriptionEntry? {
        let since = Date().addingTimeInterval(-2 * 3600)
        return TranscriptionHistory.shared.getEntries()
            .filter { $0.kind == .transcript && $0.timestamp > since }
            .first { DictationRecords.matchesDictation(prompt, dictated: $0.text) }   // newest first
    }
}
