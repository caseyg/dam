import Foundation

/// A permission prompt the Agent raised: it waits until someone answers.
public struct PermissionRequest: Identifiable, Equatable, Sendable {
    public struct Option: Identifiable, Equatable, Sendable {
        public let optionId: String
        public let name: String
        public let kind: String?

        public var id: String { optionId }
        public var isAllow: Bool { kind?.hasPrefix("allow") ?? false }
    }

    /// The JSON-RPC id the answer goes back under.
    public let rpcId: JSONValue
    public let sessionId: String
    public let toolCallId: String?
    public let title: String
    public let rawInput: JSONValue?
    public let options: [Option]

    public var id: String { toolCallId ?? rpcId.jsonString() }
}

public enum ACPEvent: Sendable {
    /// A `session/update` notification, with the platform's frame meta.
    case sessionUpdate(sessionId: String, update: JSONValue, meta: JSONValue?)
    /// A `platform/*` notification: prompt delivery, turn ends, the queue.
    case platform(method: String, params: JSONValue)
    case permissionRequest(PermissionRequest)
    /// A `session/load` answered: every replayed update came before this.
    case sessionLoaded(sessionId: String, LoadedSession)
    case closed
}

public struct ACPError: Error, Equatable, Sendable {
    public let code: Int?
    public let message: String
    public let data: JSONValue?

    public static let closed = ACPError(code: nil, message: "connection closed", data: nil)
}

/// One ACP connection to an Agent through the api-server's relay: JSON-RPC
/// over a WebSocket, with the platform's `platform/*` extensions.
public actor ACPConnection {
    public static let protocolVersion = 1

    public nonisolated let events: AsyncStream<ACPEvent>
    private let continuation: AsyncStream<ACPEvent>.Continuation
    private let channel: WebSocketChannel
    private var nextId: Int64 = 1
    private var pending: [Int64: CheckedContinuation<JSONValue, Error>] = [:]
    private var loads: [Int64: String] = [:]
    private var reader: Task<Void, Never>?
    private var isClosed = false

    public init(channel: WebSocketChannel) {
        self.channel = channel
        (events, continuation) = AsyncStream.makeStream(of: ACPEvent.self)
    }

    /// The relay's address for an Agent. A passive connection reads without
    /// counting as a person watching, so it never keeps the Agent awake.
    public static func url(host: PlatformHost, agentId: String, token: String, passive: Bool = false)
        -> URL
    {
        var query = [("token", token)]
        if passive { query.append(("passive", "1")) }
        return host.webSocket("/api/agents/\(percentEncode(agentId))/acp", query: query)
    }

    /// Starts reading frames. Call once, before the first request.
    public func start() {
        guard reader == nil else { return }
        reader = Task { [channel] in
            while !Task.isCancelled {
                guard let text = try? await channel.receive() else { break }
                if let frame = JSONValue.parse(text) { await self.handle(frame) }
            }
            self.finish()
        }
    }

    public func close() {
        channel.close()
        reader?.cancel()
        finish()
    }

    public func request(_ method: String, _ params: JSONValue = .object([:])) async throws
        -> JSONValue
    {
        if isClosed { throw ACPError.closed }
        let id = nextId
        nextId += 1
        if method == "session/load", let sessionId = params["sessionId"]?.stringValue {
            loads[id] = sessionId
        }
        let frame: JSONValue = [
            "jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": params,
        ]
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            Task {
                do {
                    try await channel.send(frame.jsonString())
                } catch {
                    self.fail(id, with: error)
                }
            }
        }
    }

    public func notify(_ method: String, _ params: JSONValue) async throws {
        let frame: JSONValue = ["jsonrpc": "2.0", "method": .string(method), "params": params]
        try await channel.send(frame.jsonString())
    }

    /// Answers a permission prompt with one of its options, or cancels it.
    public func answer(_ request: PermissionRequest, optionId: String?) async throws {
        let outcome: JSONValue =
            optionId.map { ["outcome": "selected", "optionId": .string($0)] }
            ?? ["outcome": "cancelled"]
        try await respond(to: request.rpcId, result: ["outcome": outcome])
    }

    private func respond(to id: JSONValue, result: JSONValue) async throws {
        let frame: JSONValue = ["jsonrpc": "2.0", "id": id, "result": result]
        try await channel.send(frame.jsonString())
    }

    private func fail(_ id: Int64, with error: Error) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func finish() {
        guard !isClosed else { return }
        isClosed = true
        for (_, waiter) in pending { waiter.resume(throwing: ACPError.closed) }
        pending.removeAll()
        continuation.yield(.closed)
        continuation.finish()
    }

    private func handle(_ frame: JSONValue) async {
        let method = frame["method"]?.stringValue
        let id = frame["id"]

        if method == nil, let id, let key = id.intValue.map(Int64.init) {
            guard let waiter = pending.removeValue(forKey: key) else { return }
            if let loadedSessionId = loads.removeValue(forKey: key), let result = frame["result"]
            {
                // Yielded here, in frame order, so a reader settles the
                // replay before it sees any update that follows the load.
                continuation.yield(
                    .sessionLoaded(sessionId: loadedSessionId, LoadedSession(result: result)))
            }
            if let error = frame["error"], !error.isNull {
                waiter.resume(
                    throwing: ACPError(
                        code: error["code"]?.intValue,
                        message: error["message"]?.stringValue ?? "request failed",
                        data: error["data"]))
            } else {
                waiter.resume(returning: frame["result"] ?? .null)
            }
            return
        }

        guard let method else { return }
        let params = frame["params"] ?? .object([:])

        if let id, !id.isNull {
            switch method {
            case "session/request_permission":
                if let request = Self.permissionRequest(id: id, params: params) {
                    continuation.yield(.permissionRequest(request))
                }
            case "fs/read_text_file":
                try? await respond(to: id, result: ["content": ""])
            case "fs/write_text_file":
                try? await respond(to: id, result: .object([:]))
            default:
                let frame: JSONValue = [
                    "jsonrpc": "2.0", "id": id,
                    "error": ["code": -32601, "message": "method not found"],
                ]
                try? await channel.send(frame.jsonString())
            }
            return
        }

        if method == "session/update" {
            guard let sessionId = params["sessionId"]?.stringValue, let update = params["update"]
            else { return }
            continuation.yield(
                .sessionUpdate(sessionId: sessionId, update: update, meta: params["_meta"]))
        } else if method.hasPrefix("platform/") {
            continuation.yield(.platform(method: method, params: params))
        }
    }

    static func permissionRequest(id: JSONValue, params: JSONValue) -> PermissionRequest? {
        guard let sessionId = params["sessionId"]?.stringValue else { return nil }
        let toolCall = params["toolCall"]
        let options = (params["options"]?.arrayValue ?? []).compactMap {
            option -> PermissionRequest.Option? in
            guard let optionId = option["optionId"]?.stringValue else { return nil }
            return .init(
                optionId: optionId,
                name: option["name"]?.stringValue ?? optionId,
                kind: option["kind"]?.stringValue)
        }
        return PermissionRequest(
            rpcId: id,
            sessionId: sessionId,
            toolCallId: toolCall?["toolCallId"]?.stringValue,
            title: toolCall?["title"]?.stringValue ?? "Run a tool",
            rawInput: toolCall?["rawInput"],
            options: options)
    }
}

/// What a `session/load` answered beside the replayed updates.
public struct LoadedSession: Sendable {
    /// Whether a turn is running right now.
    public let turnInFlight: Bool
    public let queue: [QueuedPrompt]
    /// A cursor to the older part of the history, when the tail was clipped.
    public let older: String?
    public let steering: String?

    public init(turnInFlight: Bool, queue: [QueuedPrompt], older: String?, steering: String?) {
        self.turnInFlight = turnInFlight
        self.queue = queue
        self.older = older
        self.steering = steering
    }

    init(result: JSONValue) {
        let meta = result.at("_meta", "platform")
        self.init(
            turnInFlight: meta?.at("turn", "inFlight")?.boolValue ?? false,
            queue: QueuedPrompt.list(meta?["queue"]),
            older: meta?.at("clipped", "older")?.stringValue,
            steering: meta?["steering"]?.stringValue)
    }
}

public extension ACPConnection {
    func initialize(clientName: String = "platform-ios", version: String = "0.1.0")
        async throws
    {
        _ = try await request(
            "initialize",
            [
                "protocolVersion": .int(Int64(Self.protocolVersion)),
                "clientCapabilities": ["fs": ["readTextFile": true, "writeTextFile": true]],
                "clientInfo": ["name": .string(clientName), "version": .string(version)],
            ])
    }

    /// Opens a new chat Session on the Agent's chat default.
    func newSession() async throws -> String {
        let result = try await request(
            "session/new",
            [
                "cwd": ".", "mcpServers": [],
                "_meta": ["platform": ["mode": "chat", "type": "regular", "follows": "chat"]],
            ])
        guard let sessionId = result["sessionId"]?.stringValue else {
            throw ACPError(code: nil, message: "the agent opened no session", data: nil)
        }
        return sessionId
    }

    /// Loads the newest tail of a Session. Its history arrives as
    /// `session/update` events before this returns.
    func loadSession(_ sessionId: String, before cursor: String? = nil) async throws
        -> LoadedSession
    {
        let token = UUID().uuidString
        let platform: JSONValue =
            cursor.map { ["replayBefore": .string($0), "loadToken": .string(token)] }
            ?? ["tail": true, "loadToken": .string(token)]
        let result = try await request(
            "session/load",
            [
                "sessionId": .string(sessionId), "cwd": ".", "mcpServers": [],
                "_meta": ["platform": platform],
            ])
        return LoadedSession(result: result)
    }

    /// Sends a prompt. Returns when the turn it starts or joins has ended;
    /// delivery is reported earlier, by `platform/promptAccepted`.
    @discardableResult
    func prompt(sessionId: String, text: String, promptId: String) async throws -> JSONValue {
        try await request(
            "session/prompt",
            [
                "sessionId": .string(sessionId),
                "prompt": [["type": "text", "text": .string(text)]],
                "_meta": ["platform": ["promptId": .string(promptId), "surface": "ios"]],
            ])
    }

    func cancel(sessionId: String) async throws {
        try await notify("session/cancel", ["sessionId": .string(sessionId)])
    }

    func removeQueued(sessionId: String, promptId: String) async throws {
        _ = try await request(
            "platform/removeQueued",
            ["sessionId": .string(sessionId), "promptId": .string(promptId)])
    }

    /// Steers a queued prompt into the running turn ("Send now").
    func steerQueued(sessionId: String, promptId: String) async throws {
        _ = try await request(
            "platform/steerQueued",
            ["sessionId": .string(sessionId), "promptId": .string(promptId)])
    }
}
