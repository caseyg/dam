import Foundation

/// A hint that something the owner sees changed. It carries no state: the
/// client reads the named list again.
public enum LiveEvent: Equatable, Sendable {
    /// The stream (re)connected, so everything may be stale.
    case sync
    case approvals(agentId: String)
    case agents(agentId: String)
    case attention(agentId: String)
    case other(topic: String)

    static func parse(_ value: JSONValue) -> LiveEvent? {
        guard let topic = value["topic"]?.stringValue else { return nil }
        let agentId = value["agentId"]?.stringValue
        switch (topic, agentId) {
        case ("sync", _): return .sync
        case ("approvals", let id?): return .approvals(agentId: id)
        case ("agents", let id?): return .agents(agentId: id)
        case ("attention", let id?): return .attention(agentId: id)
        default: return .other(topic: topic)
        }
    }
}

/// The owner's live events: the `events.owner` tRPC subscription over the
/// api-server's tRPC WebSocket, the transport the web UI uses.
public struct LiveEventStream: Sendable {
    private let host: PlatformHost
    private let connector: WebSocketConnector
    private let token: TokenSource

    public init(host: PlatformHost, connector: WebSocketConnector, token: @escaping TokenSource) {
        self.host = host
        self.connector = connector
        self.token = token
    }

    /// One connection's events. The stream ends, or throws, when the socket
    /// closes; the caller reconnects and treats the reconnect as `.sync`.
    public func events() -> AsyncThrowingStream<LiveEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let url = host.webSocket("/api/trpc-ws", query: [("connectionParams", "1")])
                    let channel = try await connector.connect(url)
                    defer { channel.close() }
                    let params: JSONValue = [
                        "method": "connectionParams",
                        "data": ["token": .string(try await token())],
                    ]
                    try await channel.send(params.jsonString())
                    let subscribe: JSONValue = [
                        "id": 1, "jsonrpc": "2.0", "method": "subscription",
                        "params": ["path": "events.owner"],
                    ]
                    try await channel.send(subscribe.jsonString())
                    while !Task.isCancelled {
                        let text = try await channel.receive()
                        if text == "PING" {
                            try await channel.send("PONG")
                            continue
                        }
                        guard text != "PONG", let frame = JSONValue.parse(text) else { continue }
                        if let error = frame["error"] {
                            throw TRPCError(
                                code: error.at("data", "code")?.stringValue,
                                httpStatus: error.at("data", "httpStatus")?.intValue ?? 0,
                                message: error["message"]?.stringValue ?? "subscription failed")
                        }
                        if frame["method"]?.stringValue == "reconnect" { break }
                        switch frame.at("result", "type")?.stringValue {
                        case "started": continuation.yield(.sync)
                        case "data":
                            if let data = frame.at("result", "data"),
                                let event = LiveEvent.parse(data)
                            {
                                continuation.yield(event)
                            }
                        case "stopped": continuation.finish(); return
                        default: break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
