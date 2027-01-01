import Foundation
import SharedModels

// MARK: - LLM Chat Client

/// Where chats go: an OpenAI-compatible server (Ollama, oMLX, LM Studio, llama.cpp, …) or Claude
/// through the Anthropic API.
public enum LLMProvider: String, CaseIterable, Sendable {
    case server
    case claude

    public static let defaultsKey = "llm.provider"
    public static var current: LLMProvider {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(LLMProvider.init) ?? .server
    }
}

/// Chat client for the configured provider. The OpenAI protocol (`/v1/chat/completions`,
/// `/v1/models`) for a server; the Messages API (`/v1/messages`) for Claude.
public class LLMClient {
    private let urlSession: URLSession
    private let provider: LLMProvider

    // MARK: Claude settings

    public static let claudeAPIKeyKey = "llm.claudeAPIKey"
    public static let claudeModelKey = "llm.claudeModel"
    public static let defaultClaudeModel = "claude-haiku-5-5"
    static let claudeBaseURL = "https://api.anthropic.com"
    static let anthropicVersion = "2026-10-21"

    public static func resolveClaudeAPIKey() -> String? {
        if let key = SecretsStore.get(claudeAPIKeyKey), !key.isEmpty { return key }
        if let env = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !env.isEmpty { return env }
        return nil
    }

    /// True when chats can go to Claude: an API key is set.
    public static var isClaudeConfigured: Bool { resolveClaudeAPIKey() != nil }

    private var claudeModel: String {
        // A mode's own model names a server model unless it is a Claude one.
        if let modelOverride, modelOverride.hasPrefix("claude-") { return modelOverride }
        let chosen = UserDefaults.standard.string(forKey: Self.claudeModelKey) ?? ""
        return chosen.isEmpty ? Self.defaultClaudeModel : chosen
    }

    private var baseURL: String {
        UserDefaults.standard.string(forKey: "readAloud.ollamaURL") ?? "http://localhost:11434"
    }

    /// A model for this client only (a dictation mode's own); nil uses the one from Accounts.
    private let modelOverride: String?

    private var model: String {
        modelOverride ?? UserDefaults.standard.string(forKey: "readAloud.ollamaModel") ?? ""
    }

    private var webSearchEnabled: Bool {
        UserDefaults.standard.bool(forKey: "readAloud.webSearchEnabled")
    }

    private var ollamaAPIKey: String? {
        if let key = SecretsStore.get("readAloud.ollamaAPIKey"), !key.isEmpty {
            return key
        }
        return ProcessInfo.processInfo.environment["OLLAMA_API_KEY"]
    }

    /// API key for the OpenAI-compatible LLM server (distinct from the ollama.com
    /// web-search key above). Sent as a Bearer token when non-empty.
    private var serverAPIKey: String? { Self.resolveServerAPIKey() }

    /// UserDefaults key the token used to live under, kept so
    /// `SecretsStore.get` can migrate an existing plaintext value.
    public static let serverAPIKeyDefaultsKey = "readAloud.llmServerAPIKey"

    static func resolveServerAPIKey() -> String? {
        // SecretsStore reads the Keychain in bundled builds and migrates any
        // legacy plaintext UserDefaults value on first read. This token used to
        // be written straight to UserDefaults, unlike its sibling ollamaAPIKey.
        if let key = SecretsStore.get(serverAPIKeyDefaultsKey), !key.isEmpty {
            return key
        }
        if let env = ProcessInfo.processInfo.environment["LLM_SERVER_API_KEY"], !env.isEmpty {
            return env
        }
        return nil
    }

    /// - Parameter provider: nil follows Settings → Accounts.
    public init(model: String? = nil, provider: LLMProvider? = nil) {
        let trimmed = model?.trimmingCharacters(in: .whitespaces)
        modelOverride = (trimmed?.isEmpty ?? true) ? nil : trimmed
        self.provider = provider ?? .current
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        urlSession = URLSession(configuration: config)
    }

    // MARK: - Streaming Chat

    /// Stream a chat completion from the LLM. Yields content tokens.
    /// - Parameter maxTokens: the longest answer; long extractions need more than a cleanup.
    public func streamChat(system: String, user: String, maxTokens: Int = 2048) -> AsyncThrowingStream<String, Error> {
        switch provider {
        case .claude: return streamClaude(system: system, user: user, maxTokens: maxTokens).reportingHealth()
        case .server: return streamServer(system: system, user: user, maxTokens: maxTokens).reportingHealth()
        }
    }

    private func streamServer(system: String, user: String, maxTokens: Int) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            // Hold the task so the consumer breaking out of the for-await
            // actually stops the request. An unstructured Task does not
            // inherit cancellation, so interrupting a read-aloud used to leave
            // the server generating and this loop parsing to completion.
            let task = Task {
                do {
                    guard !model.isEmpty else {
                        continuation.finish(throwing: LLMClientError.noModel)
                        return
                    }

                    // baseURL comes from a user-editable settings field; a
                    // stray space makes URL(string:) nil, and force-unwrapping
                    // it crashed the app on the next read-aloud.
                    guard let url = URL(string: "\(baseURL)/v1/chat/completions") else {
                        continuation.finish(throwing: LLMClientError.invalidURL(baseURL))
                        return
                    }
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    if let apiKey = serverAPIKey {
                        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                    }

                    let payload: [String: Any] = [
                        "model": model,
                        "messages": [
                            ["role": "system", "content": system],
                            ["role": "user", "content": user]
                        ],
                        "stream": true,
                        "temperature": 0.7,
                        "max_tokens": maxTokens
                    ]
                    request.httpBody = try JSONSerialization.data(withJSONObject: payload)

                    let (bytes, response) = try await urlSession.bytes(for: request)

                    guard let httpResponse = response as? HTTPURLResponse else {
                        continuation.finish(throwing: LLMClientError.connectionFailed)
                        return
                    }
                    guard httpResponse.statusCode != 401 && httpResponse.statusCode != 403 else {
                        continuation.finish(throwing: LLMClientError.authenticationFailed(httpResponse.statusCode))
                        return
                    }
                    guard httpResponse.statusCode == 200 else {
                        // The body says why ("model 'x' not found"); the status code alone doesn't.
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count >= 2000 { break }
                        }
                        continuation.finish(throwing: LLMClientError.server(
                            httpResponse.statusCode, Self.errorMessage(in: body), model: model))
                        return
                    }

                    var filter = ThinkBlockFilter()
                    // OpenAI streaming is Server-Sent Events: each chunk arrives as a
                    // `data: {json}` line, terminated by a `data: [DONE]` sentinel.
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        guard line.hasPrefix("data:") else { continue }
                        let payloadString = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
                        if payloadString == "[DONE]" { break }

                        guard let data = payloadString.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let choices = json["choices"] as? [[String: Any]],
                              let delta = choices.first?["delta"] as? [String: Any],
                              let content = delta["content"] as? String else {
                            continue
                        }
                        // Emit only text outside <think>…</think>. The old
                        // form yielded the raw delta whenever the *accumulated*
                        // stripped text was non-empty, which let an
                        // unterminated think block stream straight through.
                        let visible = filter.consume(content)
                        if !visible.isEmpty {
                            continuation.yield(visible)
                        }
                    }
                    let tail = filter.flush()
                    if !tail.isEmpty {
                        continuation.yield(tail)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch let error as URLError where error.code == .cannotConnectToHost || error.code == .cannotFindHost {
                    continuation.finish(throwing: LLMClientError.connectionFailed)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The Messages API with server-sent events: text arrives in `content_block_delta` events
    /// whose delta is a `text_delta`; thinking and other blocks are skipped.
    private func streamClaude(system: String, user: String, maxTokens: Int) -> AsyncThrowingStream<String, Error> {
        let model = claudeModel
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let apiKey = Self.resolveClaudeAPIKey() else {
                        continuation.finish(throwing: LLMClientError.noClaudeKey)
                        return
                    }
                    var request = URLRequest(url: URL(string: "\(Self.claudeBaseURL)/v1/messages")!)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
                    request.setValue(Self.anthropicVersion, forHTTPHeaderField: "anthropic-version")
                    let payload: [String: Any] = [
                        "model": model,
                        "max_tokens": maxTokens,
                        "system": system,
                        "messages": [["role": "user", "content": user]],
                        "stream": true,
                        // Cleanups and extractions need little reasoning; low effort answers fastest.
                        "output_config": ["effort": "low"],
                    ]
                    request.httpBody = try JSONSerialization.data(withJSONObject: payload)

                    let (bytes, response) = try await urlSession.bytes(for: request)
                    guard let httpResponse = response as? HTTPURLResponse else {
                        continuation.finish(throwing: LLMClientError.connectionFailed)
                        return
                    }
                    guard httpResponse.statusCode != 401 && httpResponse.statusCode != 403 else {
                        continuation.finish(throwing: LLMClientError.authenticationFailed(httpResponse.statusCode))
                        return
                    }
                    guard httpResponse.statusCode == 200 else {
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count >= 2000 { break }
                        }
                        continuation.finish(throwing: LLMClientError.server(
                            httpResponse.statusCode, Self.errorMessage(in: body), model: model))
                        return
                    }

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        guard line.hasPrefix("data:"),
                              let data = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces).data(using: .utf8),
                              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        switch event["type"] as? String {
                        case "content_block_delta":
                            if let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                               let text = delta["text"] as? String, !text.isEmpty {
                                continuation.yield(text)
                            }
                        case "error":
                            let message = (event["error"] as? [String: Any])?["message"] as? String
                            continuation.finish(throwing: LLMClientError.server(500, message, model: model))
                            return
                        case "message_stop":
                            continuation.finish()
                            return
                        default:
                            continue
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch let error as URLError where error.code == .cannotConnectToHost || error.code == .cannotFindHost || error.code == .notConnectedToInternet {
                    continuation.finish(throwing: LLMClientError.connectionFailed)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The Claude models the API key can use, newest first.
    public static func fetchClaudeModels(apiKey: String? = nil) async throws -> [String] {
        guard let key = apiKey ?? resolveClaudeAPIKey() else { throw LLMClientError.noClaudeKey }
        var request = URLRequest(url: URL(string: "\(claudeBaseURL)/v1/models?limit=100")!)
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(anthropicVersion, forHTTPHeaderField: "anthropic-version")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            if status == 401 || status == 403 { throw LLMClientError.authenticationFailed(status) }
            throw LLMClientError.server(status, errorMessage(in: data), model: "")
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }

    /// Posted after each chat: `didFail` carries the reason in `userInfo["message"]`.
    /// The app turns repeated failures into one notification instead of silent fallbacks.
    public static let didFail = Notification.Name("LLMClient.didFail")
    public static let didSucceed = Notification.Name("LLMClient.didSucceed")

    /// The server's own error text from an OpenAI- or Ollama-style error body.
    static func errorMessage(in body: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : String(text.prefix(200))
        }
        if let error = json["error"] as? [String: Any], let message = error["message"] as? String { return message }
        return json["error"] as? String ?? json["message"] as? String
    }

    /// Non-streaming chat for simple queries (e.g. affirmative check).
    public func chat(system: String, user: String, maxTokens: Int = 2048) async throws -> String {
        var result = ""
        for try await token in streamChat(system: system, user: user, maxTokens: maxTokens) {
            result += token
        }
        return Self.stripThinkBlocks(result)
    }

    // MARK: - Model Listing

    /// Fetch available models from the LLM server. Returns an empty array on any
    /// failure — used by the settings picker, where errors are non-fatal.
    /// `apiKey` defaults to the value in UserDefaults / the `LLM_SERVER_API_KEY` env var.
    public static func listModels(baseURL: String = "", apiKey: String? = nil) async -> [String] {
        do {
            return try await fetchModels(baseURL: baseURL, apiKey: apiKey)
        } catch {
            NSLog("LLMClient: failed to list models: \(error.localizedDescription)")
            return []
        }
    }

    /// Like `listModels`, but surfaces errors (authentication, connection, HTTP) so
    /// callers can distinguish "no models" from "auth required".
    public static func fetchModels(baseURL: String = "", apiKey: String? = nil) async throws -> [String] {
        let base = baseURL.isEmpty ? "http://localhost:11434" : baseURL
        guard let requestURL = URL(string: base + "/v1/models") else { return [] }

        var request = URLRequest(url: requestURL)
        request.timeoutInterval = 5
        if let key = apiKey ?? resolveServerAPIKey(), !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw LLMClientError.authenticationFailed(http.statusCode)
            }
            guard http.statusCode == 200 else {
                throw LLMClientError.server(http.statusCode, errorMessage(in: data), model: "")
            }
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["data"] as? [[String: Any]] else { return [] }
        return models.compactMap { $0["id"] as? String }.sorted()
    }

    // MARK: - Web Search

    /// Search the web via Ollama's external search endpoint (ollama.com cloud API,
    /// independent of the configured LLM server).
    public func webSearch(query: String) async -> [WebSearchResult] {
        guard webSearchEnabled, let apiKey = ollamaAPIKey, !apiKey.isEmpty else {
            return []
        }

        do {
            var request = URLRequest(url: URL(string: "https://ollama.com/api/web_search")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 15

            let payload: [String: Any] = [
                "query": query,
                "max_results": 3
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)

            let (data, _) = try await urlSession.data(for: request)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]] else {
                return []
            }

            return results.compactMap { dict in
                guard let title = dict["title"] as? String,
                      let url = dict["url"] as? String,
                      let content = dict["content"] as? String else { return nil }
                return WebSearchResult(title: title, url: url, content: content)
            }
        } catch {
            NSLog("ReadAloud: web search failed: \(error.localizedDescription)")
            return []
        }
    }

    /// Format search results as context for the LLM.
    public static func formatSearchResults(_ results: [WebSearchResult]) -> String {
        guard !results.isEmpty else { return "" }
        var lines = ["## Web Search Results\n"]
        for r in results {
            lines.append("**\(r.title)** (\(r.url))\n\(r.content)\n")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Think Block Stripping

    /// Compiled once. This used to be rebuilt on every call, and the call
    /// sites run per streamed token.
    private static let thinkBlockRegex = try? NSRegularExpression(
        pattern: "<think>.*?</think>",
        options: .dotMatchesLineSeparators
    )

    public static func stripThinkBlocks(_ text: String) -> String {
        // Remove <think>...</think> blocks (reasoning models)
        guard let regex = thinkBlockRegex else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Models

public struct WebSearchResult {
    let title: String
    let url: String
    let content: String
}

public enum LLMClientError: LocalizedError {
    case connectionFailed
    case server(Int, String?, model: String)
    case authenticationFailed(Int)
    case noModel
    case invalidURL(String)
    case noClaudeKey

    public var errorDescription: String? {
        switch self {
        case .connectionFailed:
            return "Cannot connect to LLM server. Make sure it's running."
        case .server(404, let message, let model) where !model.isEmpty && (message?.localizedCaseInsensitiveContains("not found") ?? true):
            return "The model \(model) isn't on the LLM server anymore. Pick another one in Settings → Accounts."
        case .server(let code, let message, _):
            return "The LLM server answered HTTP \(code)" + (message.map { ": \($0)" } ?? "")
        case .authenticationFailed(let code):
            return "LLM server rejected the API key (HTTP \(code)). Check the API key in Settings → Accounts."
        case .noModel:
            return "No LLM model is chosen. Pick one in Settings → Accounts."
        case .invalidURL(let base):
            return "LLM server URL is not valid: \(base). Check Settings → Accounts."
        case .noClaudeKey:
            return "No Anthropic API key is set. Add one in Settings → Accounts."
        }
    }
}

private extension AsyncThrowingStream where Element == String, Failure == Error {
    /// Pass every element through, then post `LLMClient.didSucceed` or `didFail`.
    /// A cancelled stream (the user stopped it, or a caller's timeout) posts nothing.
    func reportingHealth() -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await element in self { continuation.yield(element) }
                    if !Task.isCancelled { NotificationCenter.default.post(name: LLMClient.didSucceed, object: nil) }
                    continuation.finish()
                } catch {
                    if !Task.isCancelled, !(error is CancellationError) {
                        NotificationCenter.default.post(name: LLMClient.didFail, object: nil,
                                                        userInfo: ["message": error.localizedDescription])
                    }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
