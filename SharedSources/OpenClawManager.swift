import Foundation
import CryptoKit

// MARK: - Delegate Protocol

public protocol OpenClawManagerDelegate: AnyObject {
    func openClawDidConnect()
    func openClawDidDisconnect(error: Error?)
    func openClawDidReceiveDelta(runId: String, text: String, seq: Int)
    func openClawDidReceiveFinal(runId: String, text: String, seq: Int)
    func openClawDidReceiveError(runId: String, message: String)
    func openClawDidReceiveAborted(runId: String, partialText: String?)
    /// A run's agent moved to a new stage (`OpenClawProgress`). `ownSession` is true when the
    /// event names this manager's session key.
    func openClawDidReceiveProgress(runId: String, ownSession: Bool, stage: String)
}

// MARK: - Device Identity

private struct DeviceIdentity {
    let privateKey: Curve25519.Signing.PrivateKey
    let publicKey: Curve25519.Signing.PublicKey
    let deviceId: String  // sha256(publicKey raw bytes) as hex

    init() {
        // Try to load persisted keypair, otherwise generate new one
        if let loaded = DeviceIdentity.load() {
            self.privateKey = loaded.privateKey
            self.publicKey = loaded.publicKey
            self.deviceId = loaded.deviceId
        } else {
            let key = Curve25519.Signing.PrivateKey()
            self.privateKey = key
            self.publicKey = key.publicKey
            self.deviceId = DeviceIdentity.deriveDeviceId(from: key.publicKey)
            self.save()
        }
    }

    static func deriveDeviceId(from publicKey: Curve25519.Signing.PublicKey) -> String {
        let hash = SHA256.hash(data: publicKey.rawRepresentation)
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    var publicKeyBase64URL: String {
        base64URLEncode(publicKey.rawRepresentation)
    }

    func sign(_ message: Data) -> String? {
        guard let signature = try? privateKey.signature(for: message) else { return nil }
        return base64URLEncode(signature)
    }

    // MARK: - Persistence

    private static var keyFilePath: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Murmur")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("device-key.bin")
    }

    private func save() {
        try? privateKey.rawRepresentation.write(to: DeviceIdentity.keyFilePath)
    }

    private static func load() -> DeviceIdentity? {
        guard let data = try? Data(contentsOf: keyFilePath),
              let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else {
            return nil
        }
        // Use memberwise init bypass
        var identity = DeviceIdentity(privateKey: key)
        return identity
    }

    // Private init for loading
    private init(privateKey: Curve25519.Signing.PrivateKey) {
        self.privateKey = privateKey
        self.publicKey = privateKey.publicKey
        self.deviceId = DeviceIdentity.deriveDeviceId(from: privateKey.publicKey)
    }
}

private func base64URLEncode(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

// MARK: - OpenClawManager

public class OpenClawManager: NSObject {
    public weak var delegate: OpenClawManagerDelegate?

    private let url: String
    private let token: String
    private let password: String?
    private let sessionKey: String
    private let deviceIdentity: DeviceIdentity

    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession!
    private var listenTask: Task<Void, Never>?

    /// Assembled text per run: a chat delta carries only the appended text (main thread).
    private var runText: [String: String] = [:]
    /// The last non-empty text passed on per run, to compare with the final message.
    private var shownText: [String: String] = [:]
    /// `chat.send` request id → its run id, so a refused send fails its run at once (main thread).
    private var pendingSends: [String: String] = [:]
    /// Agent streams already logged per run, one log line each.
    private var loggedAgentStreams: Set<String> = []
    /// From `hello-ok.policy.tickIntervalMs`; the Gateway ticks at least this often.
    private var tickInterval: TimeInterval = 30
    private var lastFrameAt = Date()
    private var silenceTimer: Timer?

    public private(set) var isConnected = false
    public private(set) var isAuthenticated = false
    public private(set) var isPendingPairing = false

    /// Callback fired when connection state changes: (isConnected, isAuthenticated, isPendingPairing).
    /// Owned by the AppDelegate for the menu-bar status hint — use
    /// `addStatusObserver` from anywhere else rather than overwriting it.
    public var onStatusChange: ((Bool, Bool, Bool) -> Void)?

    /// Secondary status observers, keyed by the token `addStatusObserver`
    /// returns. A single-slot callback meant the settings tab silently took
    /// over the AppDelegate's handler for the rest of the session, freezing
    /// the menu-bar OpenClaw hint.
    private var statusObservers: [UUID: (Bool, Bool, Bool) -> Void] = [:]

    /// Register a status observer. Keep the token and pass it to
    /// `removeStatusObserver` when the observer goes away.
    @discardableResult
    public func addStatusObserver(_ observer: @escaping (Bool, Bool, Bool) -> Void) -> UUID {
        let token = UUID()
        DispatchQueue.main.async { [weak self] in
            self?.statusObservers[token] = observer
        }
        return token
    }

    public func removeStatusObserver(_ token: UUID) {
        DispatchQueue.main.async { [weak self] in
            self?.statusObservers.removeValue(forKey: token)
        }
    }

    public var deviceId: String { deviceIdentity.deviceId }

    private var reconnectAttempt = 0
    private let maxReconnectAttempt = 8
    private var reconnectTask: Task<Void, Never>?
    private var shouldReconnect = true

    private var requestCounter = 0

    public init(url: String, token: String, password: String? = nil, sessionKey: String = "voice-assistant") {
        self.url = url
        self.token = token
        self.password = password
        self.sessionKey = sessionKey
        self.deviceIdentity = DeviceIdentity()
        super.init()
        self.urlSession = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        NSLog("OpenClaw: device id = \(deviceIdentity.deviceId.prefix(16))...")
    }

    deinit {
        // Tear down directly — do NOT route through disconnect(), which calls
        // fireStatusChange() and captures `[weak self]`. Forming a weak
        // reference to an object that is already deallocating is a hard runtime
        // trap (objc_initWeak → _objc_fatal → SIGABRT). This deinit can run on
        // the URLSession work queue when invalidateAndCancel() releases the
        // session's last strong reference to its delegate (self).
        shouldReconnect = false
        reconnectTask?.cancel()
        listenTask?.cancel()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
    }

    // MARK: - Connection

    public func connect() {
        // All connection state (isConnected/isAuthenticated/webSocketTask/
        // reconnectAttempt) is owned by the main thread; reconnect tasks and
        // delegate-queue callbacks hop here before touching it.
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.connect() }
            return
        }
        guard !isConnected else { return }
        guard let wsURL = URL(string: url) else {
            NSLog("OpenClaw: invalid URL: \(url)")
            let error = NSError(domain: "OpenClaw", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Invalid gateway URL: \(url)"
            ])
            delegate?.openClawDidDisconnect(error: error)
            return
        }

        shouldReconnect = true
        isConnected = true  // Set immediately to prevent concurrent connects
        fireStatusChange()
        let task = urlSession.webSocketTask(with: wsURL)
        task.resume()
        webSocketTask = task
        NSLog("OpenClaw: connecting to \(url)")
        startListening()
    }

    /// Connect and wait until authentication completes, or give up after
    /// `timeout`. Replaces the fixed-sleep pattern at call sites, which
    /// discarded the user's recording whenever the handshake took longer
    /// than the sleep.
    public func connectAndWaitForAuth(timeout: TimeInterval = 10) async -> Bool {
        if isAuthenticated { return true }
        connect()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isAuthenticated { return true }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return isAuthenticated
    }

    public func disconnect() {
        shouldReconnect = false
        reconnectTask?.cancel()
        reconnectTask = nil
        listenTask?.cancel()
        listenTask = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        isConnected = false
        isAuthenticated = false
        isPendingPairing = false
        stopSilenceWatch()
        runText.removeAll()
        shownText.removeAll()
        pendingSends.removeAll()
        loggedAgentStreams.removeAll()
        fireStatusChange()
    }

    /// Permanently tear down this manager before discarding it. URLSession
    /// retains its delegate (self) until the session is invalidated, so a
    /// manager dropped without this call — e.g. on settings re-save — leaks
    /// itself, the session, and its worker threads; `deinit` never runs.
    public func shutdown() {
        disconnect()
        urlSession.invalidateAndCancel()
    }

    // MARK: - Chat

    public func sendChat(text: String, sessionKey: String? = nil) -> String {
        let idempotencyKey = UUID().uuidString
        let key = sessionKey ?? self.sessionKey
        let id = nextRequestId()

        let params: [String: Any] = [
            "sessionKey": key,
            "message": text,
            "idempotencyKey": idempotencyKey
        ]

        let frame: [String: Any] = [
            "type": "req",
            "id": id,
            "method": "chat.send",
            "params": params
        ]

        pendingSends[id] = idempotencyKey
        sendJSON(frame)
        NSLog("OpenClaw: sent chat.send (idempotencyKey=\(idempotencyKey))")
        return idempotencyKey
    }

    public func abortChat(runId: String, sessionKey: String? = nil) {
        let key = sessionKey ?? self.sessionKey
        let id = nextRequestId()

        let frame: [String: Any] = [
            "type": "req",
            "id": id,
            "method": "chat.abort",
            "params": [
                "sessionKey": key,
                "runId": runId
            ]
        ]

        sendJSON(frame)
        NSLog("OpenClaw: sent chat.abort (runId=\(runId))")
    }

    private func fireStatusChange() {
        let connected = isConnected
        let authenticated = isAuthenticated
        let pending = isPendingPairing
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.onStatusChange?(connected, authenticated, pending)
            for observer in self.statusObservers.values {
                observer(connected, authenticated, pending)
            }
        }
    }

    // MARK: - Private: Listening

    private func startListening() {
        listenTask?.cancel()
        listenTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self = self, let ws = self.webSocketTask else { return }
                do {
                    let message = try await ws.receive()
                    // Handle on main: hello-ok / challenge handlers mutate
                    // connection state, which is main-owned.
                    DispatchQueue.main.async { self.handleMessage(message) }
                } catch {
                    if !Task.isCancelled {
                        NSLog("OpenClaw: WebSocket receive error: \(error.localizedDescription)")
                        self.handleDisconnect(error: error)
                    }
                    return
                }
            }
        }
    }

    private func handleMessage(_ message: URLSessionWebSocketTask.Message) {
        lastFrameAt = Date()
        guard case .string(let text) = message,
              let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }

        switch type {
        case "event":
            handleEvent(json)
        case "res":
            handleResponse(json)
        default:
            break
        }
    }

    private func handleEvent(_ json: [String: Any]) {
        guard let event = json["event"] as? String else { return }
        let payload = json["payload"] as? [String: Any] ?? [:]

        switch event {
        case "connect.challenge":
            handleConnectChallenge(payload)

        case "chat":
            handleChatEvent(payload)

        case "agent":
            handleAgentEvent(payload)

        case "tick":
            break

        default:
            break
        }
    }

    private func handleResponse(_ json: [String: Any]) {
        let ok = json["ok"] as? Bool ?? false
        let payload = json["payload"] as? [String: Any] ?? [:]

        if let id = json["id"] as? String, let runId = pendingSends.removeValue(forKey: id) {
            if ok {
                DispatchQueue.main.async { [weak self] in
                    self?.delegate?.openClawDidReceiveProgress(runId: runId, ownSession: true, stage: "Waiting for OpenClaw")
                }
            } else {
                let error = json["error"] as? [String: Any]
                let message = error?["message"] as? String ?? "The gateway refused the question"
                NSLog("OpenClaw: chat.send refused: [\(error?["code"] as? String ?? "?")] \(message)")
                DispatchQueue.main.async { [weak self] in
                    self?.delegate?.openClawDidReceiveError(runId: runId, message: message)
                }
            }
            return
        }

        if ok {
            if let payloadType = payload["type"] as? String, payloadType == "hello-ok" {
                isAuthenticated = true
                reconnectAttempt = 0
                isPendingPairing = false
                let server = payload["server"] as? [String: Any]
                let policy = payload["policy"] as? [String: Any]
                if let ms = (policy?["tickIntervalMs"] as? NSNumber)?.doubleValue, ms > 0 { tickInterval = ms / 1000 }
                NSLog("OpenClaw: authenticated successfully (gateway \(server?["version"] as? String ?? "?"), protocol \(payload["protocol"] ?? "?"), tick \(Int(tickInterval))s)")
                startSilenceWatch()
                fireStatusChange()
                DispatchQueue.main.async { [weak self] in
                    self?.delegate?.openClawDidConnect()
                }
            }
        } else {
            if let errorDict = json["error"] as? [String: Any] {
                let code = errorDict["code"] as? String ?? "?"
                let message = errorDict["message"] as? String ?? "unknown"
                NSLog("OpenClaw: request failed: [\(code)] \(message)")

                if code == "NOT_PAIRED" {
                    if !isPendingPairing {
                        isPendingPairing = true
                        NSLog("OpenClaw: device pending approval — run 'openclaw devices approve' to pair. Will retry automatically.")
                        fireStatusChange()
                    }
                    // Don't schedule here — handleDisconnect will fire from the server closing the socket
                }
            } else {
                NSLog("OpenClaw: request failed: \(json)")
            }
        }
    }

    // MARK: - Private: Protocol Handlers

    private func handleConnectChallenge(_ payload: [String: Any]) {
        let nonce = payload["nonce"] as? String ?? ""
        NSLog("OpenClaw: received connect.challenge (nonce=\(nonce.prefix(8))...)")

        let id = nextRequestId()
        let clientId = "openclaw-macos"
        let clientMode = "cli"
        let role = "operator"
        let scopes = ["operator.read", "operator.write"]
        // The Gateway checks the signature time against its own clock: sign with the challenge's
        // `ts`. Older Gateways sent no `ts`; fall back to this Mac's clock for them.
        let signedAt = (payload["ts"] as? NSNumber)?.intValue ?? Int(Date().timeIntervalSince1970 * 1000)

        // Build v3 signature payload:
        // v3|<deviceId>|<clientId>|<clientMode>|<role>|<scopes>|<signedAtMs>|<token>|<nonce>|<platform>|<deviceFamily>
        let scopesStr = scopes.joined(separator: ",")
        let sigPayload = "v3|\(deviceIdentity.deviceId)|\(clientId)|\(clientMode)|\(role)|\(scopesStr)|\(signedAt)|\(token)|\(nonce)|macos|"

        guard let sigPayloadData = sigPayload.data(using: .utf8),
              let signature = deviceIdentity.sign(sigPayloadData) else {
            NSLog("OpenClaw: failed to sign connect challenge")
            return
        }

        var auth: [String: Any] = ["token": token]
        if let password = password, !password.isEmpty {
            auth["password"] = password
        }

        let frame: [String: Any] = [
            "type": "req",
            "id": id,
            "method": "connect",
            "params": [
                "minProtocol": 4,
                "maxProtocol": 4,
                "role": role,
                "scopes": scopes,
                "client": [
                    "id": clientId,
                    "displayName": "Murmur",
                    "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                    "platform": "macos",
                    "mode": clientMode
                ],
                "device": [
                    "id": deviceIdentity.deviceId,
                    "publicKey": deviceIdentity.publicKeyBase64URL,
                    "signature": signature,
                    "signedAt": signedAt,
                    "nonce": nonce
                ],
                "auth": auth
            ] as [String: Any]
        ]

        sendJSON(frame)
    }

    private func handleAgentEvent(_ payload: [String: Any]) {
        guard let runId = payload["runId"] as? String,
              let stream = payload["stream"] as? String else { return }
        let data = payload["data"] as? [String: Any] ?? [:]
        if loggedAgentStreams.insert("\(runId)|\(stream)").inserted {
            NSLog("OpenClaw: agent stream '\(stream)' for run \(runId.prefix(8))")
        }
        guard let stage = OpenClawProgress.stage(stream: stream, data: data) else { return }
        let eventKey = payload["sessionKey"] as? String
        let ownSession = eventKey.map { $0 == sessionKey || $0.hasSuffix(":" + sessionKey) } ?? false
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.openClawDidReceiveProgress(runId: runId, ownSession: ownSession, stage: stage)
        }
    }

    private func handleChatEvent(_ payload: [String: Any]) {
        guard let state = payload["state"] as? String,
              let runId = payload["runId"] as? String else { return }

        let seq = payload["seq"] as? Int ?? 0
        let text = OpenClawChatText.apply(payload, to: runText[runId] ?? "")

        switch state {
        case "delta":
            runText[runId] = text
            // Before the final message the Gateway clears the live preview (`replace` with an
            // empty `deltaText`). Passing that on blanked and shrank the overlay for an instant.
            guard !text.isEmpty else { return }
            shownText[runId] = text
            DispatchQueue.main.async { [weak self] in
                self?.delegate?.openClawDidReceiveDelta(runId: runId, text: text, seq: seq)
            }

        case "final":
            if let streamed = shownText.removeValue(forKey: runId), streamed != text {
                let same = zip(streamed, text).prefix { $0 == $1 }.count
                NSLog("OpenClaw: final text differs from the streamed text (streamed \(streamed.count), final \(text.count) chars, first difference at \(same))")
            }
            runText[runId] = nil
            DispatchQueue.main.async { [weak self] in
                self?.delegate?.openClawDidReceiveFinal(runId: runId, text: text, seq: seq)
            }

        case "error":
            runText[runId] = nil
            shownText[runId] = nil
            let errorMessage = payload["errorMessage"] as? String ?? "Unknown error"
            DispatchQueue.main.async { [weak self] in
                self?.delegate?.openClawDidReceiveError(runId: runId, message: errorMessage)
            }

        case "aborted":
            runText[runId] = nil
            shownText[runId] = nil
            DispatchQueue.main.async { [weak self] in
                self?.delegate?.openClawDidReceiveAborted(runId: runId, partialText: text.isEmpty ? nil : text)
            }

        default:
            break
        }
    }

    // MARK: - Private: Helpers

    private func nextRequestId() -> String {
        requestCounter += 1
        return "req-\(requestCounter)"
    }

    private func sendJSON(_ object: Any) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let string = String(data: data, encoding: .utf8) else {
            NSLog("OpenClaw: failed to serialize JSON")
            return
        }

        webSocketTask?.send(.string(string)) { error in
            if let error = error {
                NSLog("OpenClaw: send error: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Private: Reconnection

    // MARK: - Private: Silence

    /// A connection that went quiet (sleep, network change, a Gateway that vanished) can look
    /// open forever. The Gateway ticks every `tickInterval`; like its reference client, close
    /// after two intervals without any frame and reconnect.
    private func startSilenceWatch() {
        silenceTimer?.invalidate()
        lastFrameAt = Date()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: tickInterval, repeats: true) { [weak self] _ in
            guard let self = self, self.isAuthenticated else { return }
            let silent = Date().timeIntervalSince(self.lastFrameAt)
            guard silent > 2 * self.tickInterval else { return }
            NSLog("OpenClaw: no frames for \(Int(silent))s — reconnecting")
            let task = self.webSocketTask
            self.handleDisconnect(error: NSError(domain: "OpenClaw", code: 4000, userInfo: [
                NSLocalizedDescriptionKey: "The gateway stopped responding"]))
            task?.cancel(with: .goingAway, reason: nil)
        }
    }

    private func stopSilenceWatch() {
        silenceTimer?.invalidate()
        silenceTimer = nil
    }

    private func handleDisconnect(error: Error?) {
        // Both the receive-loop failure and URLSession's didCloseWith fire
        // for a single drop. Serialize on main so the guard below reliably
        // lets only the first run teardown — otherwise two reconnect timers
        // race each other.
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.handleDisconnect(error: error) }
            return
        }
        guard isConnected || webSocketTask != nil else { return }

        let wasAuthenticated = isAuthenticated
        isConnected = false
        isAuthenticated = false
        webSocketTask = nil
        stopSilenceWatch()
        runText.removeAll()
        shownText.removeAll()
        fireStatusChange()

        delegate?.openClawDidDisconnect(error: error)

        // Reconnect if we were authenticated, or if we're waiting for pairing approval
        if shouldReconnect && (wasAuthenticated || isPendingPairing) {
            scheduleReconnect()
        }
    }

    private func scheduleReconnect() {
        reconnectTask?.cancel()
        let maxAttempts = isPendingPairing ? 60 : maxReconnectAttempt  // Keep trying longer during pairing
        guard reconnectAttempt < maxAttempts else {
            NSLog("OpenClaw: max reconnect attempts reached")
            isPendingPairing = false
            fireStatusChange()
            return
        }

        let delay = isPendingPairing ? 5.0 : min(pow(2.0, Double(reconnectAttempt)), 30.0)
        reconnectAttempt += 1
        if !isPendingPairing {
            NSLog("OpenClaw: reconnecting in \(delay)s (attempt \(reconnectAttempt))")
        }

        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.connect()
        }
    }
}

// MARK: - URLSessionWebSocketDelegate

extension OpenClawManager: URLSessionWebSocketDelegate {
    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        NSLog("OpenClaw: WebSocket opened")
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        NSLog("OpenClaw: WebSocket closed (code=\(closeCode.rawValue))")
        handleDisconnect(error: nil)
    }
}

/// Assembles a run's text from `chat` events. Since protocol v4 a delta carries only the
/// appended text in `deltaText` (`replace: true` makes it the whole text); the first text frame
/// of a run, and older Gateways, send the complete `message` instead.
enum OpenClawChatText {
    static func apply(_ payload: [String: Any], to current: String) -> String {
        if let message = payload["message"] as? [String: Any] {
            return text(of: message)
        }
        guard let delta = payload["deltaText"] as? String else { return current }
        return (payload["replace"] as? Bool ?? false) ? delta : current + delta
    }

    static func text(of message: [String: Any]) -> String {
        if let content = message["content"] as? [[String: Any]] {
            return content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        }
        return message["text"] as? String ?? ""
    }
}
