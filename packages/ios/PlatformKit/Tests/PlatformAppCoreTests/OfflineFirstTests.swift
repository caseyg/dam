import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import PlatformKit
@testable import PlatformAppCore

private let install = PlatformHost("https://install.example.com")!

/// Refuses connections until opened, then hands out sockets from a factory.
private final class Gate: WebSocketConnector, @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private let make: () -> FakeSocket
    private(set) var sockets: [FakeSocket] = []

    init(open: Bool = false, _ make: @escaping () -> FakeSocket = scriptedAgent) {
        isOpen = open
        self.make = make
    }

    func setOpen(_ open: Bool) {
        lock.lock(); defer { lock.unlock() }
        isOpen = open
    }

    func connect(_ url: URL) async throws -> WebSocketChannel {
        lock.lock(); defer { lock.unlock() }
        guard isOpen else { throw URLError(.cannotConnectToHost) }
        let socket = make()
        sockets.append(socket)
        return socket
    }

    var prompts: [JSONValue] {
        lock.lock(); defer { lock.unlock() }
        return sockets.flatMap(\.sentJSON).filter { $0["method"] == "session/prompt" }
    }
}

/// An Agent that replays a set history on load and answers each prompt
/// with an error, or never at all.
private func agent(
    history: [JSONValue] = [], promptError: String? = nil, answerPrompts: Bool = false
) -> FakeSocket {
    let socket = FakeSocket()
    socket.onSend = { socket, frame, _ in
        guard let frame, let id = frame["id"] else { return }
        let sessionId = frame.at("params", "sessionId") ?? "s1"
        switch frame["method"]?.stringValue {
        case "initialize":
            socket.push(["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": 1]])
        case "session/load":
            for update in history {
                socket.push(["jsonrpc": "2.0", "method": "session/update", "params": [
                    "sessionId": sessionId, "update": update,
                ]])
            }
            socket.push(["jsonrpc": "2.0", "id": id, "result": .object([:])])
        case "session/prompt":
            if let promptError {
                socket.push(["jsonrpc": "2.0", "id": id, "error": [
                    "code": -32000, "message": .string(promptError),
                ]])
            } else if answerPrompts {
                socket.push(["jsonrpc": "2.0", "id": id, "result": ["stopReason": "end_turn"]])
            }
        default: break
        }
    }
    return socket
}

private func userEcho(_ id: String, _ text: String) -> JSONValue {
    ["sessionUpdate": "user_message_chunk", "messageId": .string(id),
     "content": ["type": "text", "text": .string(text)]]
}

private func reply(_ text: String) -> JSONValue {
    ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": .string(text)]]
}

private let forever: @Sendable (TimeInterval) async throws -> Void = { _ in
    try await Task.sleep(nanoseconds: 60_000_000_000)
}

@MainActor
final class OfflineFirstTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cache-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func workspace(_ connector: WebSocketConnector, cache: LocalCache) -> Workspace {
        Workspace(
            host: install, http: FakeHTTP { _, _ in (200, #"{"result":{"data":[]}}"#) },
            connector: connector, token: { "tok" }, cache: cache)
    }

    private func model(_ space: Workspace, session: String? = "s1") -> SessionModel {
        SessionModel(
            workspace: space, agentId: "a1", sessionId: session, saveDelay: 0, sleep: forever)
    }

    private func settle(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("condition never held")
    }

    func testTheCacheKeepsSessionsHomeAndOutboxes() throws {
        let cache = LocalCache(root: root, maxSessions: 2)
        var transcript = Transcript()
        transcript.apply(update: userEcho("m1", "hi"))
        transcript.apply(update: reply("hello"))
        for id in ["s1", "s2", "s3"] {
            cache.saveSession(
                SavedSession(
                    agentId: "a1", sessionId: id, title: id, savedAt: Date(),
                    messages: transcript.tail(50)),
                host: install)
        }
        cache.saveOutbox(
            [OutboxItem(id: "p1", text: "later", createdAt: Date())],
            host: install, agentId: "a1", sessionId: "s1")

        let saved = try XCTUnwrap(cache.session(host: install, agentId: "a1", sessionId: "s3"))
        XCTAssertEqual(saved.messages.map(\.text), ["hi", "hello"])
        XCTAssertEqual(saved.messages.map(\.role), [.user, .assistant])
        // Only two sessions are kept, but the outbox is never dropped.
        let kept = ["s1", "s2", "s3"].filter {
            cache.session(host: install, agentId: "a1", sessionId: $0) != nil
        }
        XCTAssertEqual(kept.count, 2)
        XCTAssertEqual(
            cache.outbox(host: install, agentId: "a1", sessionId: "s1").map(\.text), ["later"])

        cache.saveHome(
            SavedHome(
                agents: [Agent(id: "a1", name: "dev", state: .running)],
                attention: AttentionList(items: []), approvals: [], pins: [], savedAt: Date()),
            host: install)
        let space = workspace(Gate(), cache: cache)
        XCTAssertTrue(space.showingSaved)
        XCTAssertTrue(space.hasLoaded)
        XCTAssertEqual(space.agents.map(\.name), ["dev"])
    }

    func testASavedSessionShowsAtOnceWhileTheAgentIsUnreachable() async throws {
        let cache = LocalCache(root: root)
        var transcript = Transcript()
        transcript.apply(update: userEcho("m1", "what changed?"))
        transcript.apply(update: reply("two files"))
        cache.saveSession(
            SavedSession(
                agentId: "a1", sessionId: "s1", title: nil, savedAt: Date(),
                messages: transcript.tail(50)),
            host: install)

        let session = model(workspace(Gate(), cache: cache))
        await session.open()
        XCTAssertEqual(session.transcript.messages.map(\.text), ["what changed?", "two files"])
        XCTAssertTrue(session.showingSaved)
        guard case .offline = session.phase else { return XCTFail("expected to be offline") }
        session.close()
    }

    func testTheLiveHistoryReplacesTheSavedOne() async throws {
        let cache = LocalCache(root: root)
        var transcript = Transcript()
        transcript.apply(update: reply("old"))
        cache.saveSession(
            SavedSession(
                agentId: "a1", sessionId: "s1", title: nil, savedAt: Date(),
                messages: transcript.tail(50)),
            host: install)
        let gate = Gate(open: true) { agent(history: [reply("old"), reply(" and new")]) }

        let session = model(workspace(gate, cache: cache))
        await session.open()
        try await settle { !session.showingSaved }
        XCTAssertEqual(session.transcript.messages.map(\.text), ["old and new"])
        let saved = cache.session(host: install, agentId: "a1", sessionId: "s1")
        XCTAssertEqual(saved?.messages.map(\.text), ["old and new"])
        session.close()
    }

    func testMessagesWrittenOfflineAreSentInOrderOnceConnected() async throws {
        let cache = LocalCache(root: root)
        let gate = Gate()
        let session = model(workspace(gate, cache: cache))
        await session.open()

        session.draft = "first"
        await session.send()
        session.draft = "second"
        await session.send()
        XCTAssertEqual(session.transcript.messages.map(\.text), ["first", "second"])
        XCTAssertTrue(session.transcript.messages.allSatisfy(\.unconfirmed))
        XCTAssertEqual(
            cache.outbox(host: install, agentId: "a1", sessionId: "s1").map(\.text),
            ["first", "second"])

        gate.setOpen(true)
        session.retryNow()
        try await settle { session.outbox.isEmpty }
        XCTAssertEqual(
            gate.prompts.compactMap { $0.at("params", "prompt")?.arrayValue?.first?["text"]?.stringValue },
            ["first", "second"])
        // Each goes under the id it was shown with, so the echo replaces it.
        XCTAssertEqual(
            gate.prompts.compactMap { $0.at("params", "_meta", "platform", "promptId")?.stringValue },
            session.transcript.messages.filter { $0.role == .user }.map(\.id))
        XCTAssertTrue(cache.outbox(host: install, agentId: "a1", sessionId: "s1").isEmpty)
        session.close()
    }

    func testARefusedMessageStaysUntilRetriedOrDeleted() async throws {
        let cache = LocalCache(root: root)
        let gate = Gate(open: true) { agent(promptError: "agent is busy") }
        let session = model(workspace(gate, cache: cache))
        await session.open()
        try await settle { session.phase == .ready }

        session.draft = "do it"
        await session.send()
        try await settle { session.outbox.first?.state == .failed }
        XCTAssertEqual(session.transcript.messages.first?.error, "agent is busy")
        XCTAssertEqual(cache.outbox(host: install, agentId: "a1", sessionId: "s1").first?.state, .failed)

        // A message written after it waits behind it.
        session.draft = "and then this"
        await session.send()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(gate.prompts.count, 1)

        session.retry(session.outbox[0].id)
        try await settle { gate.prompts.count == 2 && session.outbox.first?.state == .failed }
        XCTAssertEqual(session.outbox.map(\.state), [.failed, .waiting])

        session.discard(session.outbox[0].id)
        try await settle { gate.prompts.count == 3 }
        XCTAssertEqual(session.transcript.messages.map(\.text), ["and then this"])
        session.close()
    }

    func testTheOutboxSurvivesARestart() async throws {
        let cache = LocalCache(root: root)
        let first = model(workspace(Gate(), cache: cache))
        await first.open()
        first.draft = "while away"
        await first.send()
        first.close()

        let gate = Gate()
        let second = model(workspace(gate, cache: cache))
        await second.open()
        XCTAssertEqual(second.transcript.messages.map(\.text), ["while away"])
        XCTAssertEqual(second.outbox.map(\.state), [.waiting])

        gate.setOpen(true)
        second.retryNow()
        try await settle { second.outbox.isEmpty }
        XCTAssertEqual(gate.prompts.count, 1)
        second.close()
    }

    func testAMessageCutOffMidSendIsSettledByTheHistoryNotResent() async throws {
        let cache = LocalCache(root: root)
        cache.saveOutbox(
            [
                OutboxItem(id: "got-it", text: "arrived", createdAt: Date(), state: .uncertain),
                OutboxItem(id: "lost", text: "lost", createdAt: Date(), state: .uncertain),
            ],
            host: install, agentId: "a1", sessionId: "s1")
        let gate = Gate(open: true) { agent(history: [userEcho("got-it", "arrived")]) }

        let session = model(workspace(gate, cache: cache))
        await session.open()
        try await settle { !session.showingSaved && session.outbox.count == 1 }
        XCTAssertEqual(session.outbox.first?.id, "lost")
        XCTAssertEqual(session.outbox.first?.state, .failed)
        XCTAssertEqual(session.transcript.messages.map(\.text), ["arrived", "lost"])
        XCTAssertTrue(gate.prompts.isEmpty)
        session.close()
    }

    func testAPromptAnsweredWithoutADeliveryReportStopsShowingAsSending() async throws {
        let cache = LocalCache(root: root)
        let gate = Gate(open: true) { agent(answerPrompts: true) }
        let session = model(workspace(gate, cache: cache))
        await session.open()
        try await settle { session.phase == .ready }

        session.draft = "ship it"
        await session.send()
        try await settle { session.outbox.isEmpty }
        XCTAssertEqual(session.transcript.messages.map(\.text), ["ship it"])
        XCTAssertFalse(session.transcript.messages[0].unconfirmed)
        session.close()
    }
}
