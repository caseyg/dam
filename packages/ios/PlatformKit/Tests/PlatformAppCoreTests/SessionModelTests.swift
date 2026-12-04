import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import PlatformKit
@testable import PlatformAppCore

private let host = PlatformHost("https://install.example.com")!

/// A scripted Agent: answers the handshake, replays one message on a load,
/// and runs each prompt as an accepted, started and ended turn.
func scriptedAgent() -> FakeSocket {
    let socket = FakeSocket()
    socket.onSend = { socket, frame, _ in
        guard let frame, let id = frame["id"] else { return }
        let sessionId = frame.at("params", "sessionId") ?? "new-1"
        switch frame["method"]?.stringValue {
        case "initialize":
            socket.push(["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": 1]])
        case "session/new":
            socket.push(["jsonrpc": "2.0", "id": id, "result": ["sessionId": "new-1"]])
        case "session/load":
            socket.push(["jsonrpc": "2.0", "method": "session/update", "params": [
                "sessionId": sessionId,
                "update": ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "earlier"]],
            ]])
            socket.push(["jsonrpc": "2.0", "id": id, "result": ["_meta": ["platform": ["turn": ["inFlight": false]]]]])
        case "session/prompt":
            let promptId = frame.at("params", "_meta", "platform", "promptId") ?? ""
            socket.push(["jsonrpc": "2.0", "method": "platform/promptAccepted", "params": ["sessionId": sessionId, "promptId": promptId, "queued": false]])
            socket.push(["jsonrpc": "2.0", "method": "platform/promptStarted", "params": ["sessionId": sessionId, "promptId": promptId]])
            socket.push(["jsonrpc": "2.0", "method": "session/update", "params": [
                "sessionId": sessionId,
                "update": ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "on it"]],
            ]])
            socket.push(["jsonrpc": "2.0", "id": "perm-1", "method": "session/request_permission", "params": [
                "sessionId": sessionId, "toolCall": ["toolCallId": "t1", "title": "Run tests"],
                "options": [["optionId": "ok", "name": "Allow", "kind": "allow_once"]],
            ]])
            socket.push(["jsonrpc": "2.0", "method": "platform/turnEnded", "params": ["sessionId": sessionId, "promptId": promptId, "stopReason": "end_turn"]])
            socket.push(["jsonrpc": "2.0", "id": id, "result": ["stopReason": "end_turn"]])
        default: break
        }
    }
    return socket
}

@MainActor
final class SessionModelTests: XCTestCase {
    private func workspace(_ socket: FakeSocket, http: FakeHTTP? = nil) -> Workspace {
        Workspace(
            host: host, http: http ?? FakeHTTP { _, _ in (200, #"{"result":{"data":[]}}"#) },
            connector: socket, token: { "tok" })
    }

    private func settle(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("condition never held")
    }

    func testOpeningAnExistingSessionShowsItsHistory() async throws {
        let socket = scriptedAgent()
        let model = SessionModel(workspace: workspace(socket), agentId: "a1", sessionId: "s1")
        await model.open()

        XCTAssertEqual(model.phase, .ready)
        // The load settles after its replay, so the replayed reply stops
        // showing as running one event later than it appears.
        try await settle { model.transcript.messages.first?.streaming == false }
        XCTAssertEqual(model.transcript.messages.map(\.text), ["earlier"])
        XCTAssertEqual(
            socket.connectedURL?.absoluteString,
            "wss://install.example.com/api/agents/a1/acp?token=tok")
    }

    func testANewChatOpensItsSessionOnTheFirstSendAndRunsTheTurn() async throws {
        let socket = scriptedAgent()
        let model = SessionModel(workspace: workspace(socket), agentId: "a1", sessionId: nil)
        await model.open()
        XCTAssertTrue(model.transcript.isEmpty)
        XCTAssertFalse(socket.sentJSON.contains { $0["method"] == "session/load" })

        model.draft = "  run the tests "
        await model.send()

        try await settle { model.sessionId == "new-1" }
        XCTAssertEqual(model.draft, "")
        try await settle { model.transcript.messages.count == 2 && !model.isWorking }
        XCTAssertEqual(model.transcript.messages.map(\.text), ["run the tests", "on it"])
        XCTAssertFalse(model.transcript.messages[0].unconfirmed)

        try await settle { model.permissions.count == 1 }
        await model.answer(model.permissions[0], optionId: "ok")
        XCTAssertTrue(model.permissions.isEmpty)
        let answer = socket.sentJSON.first { $0["id"] == "perm-1" }
        XCTAssertEqual(answer?.at("result", "outcome", "optionId"), "ok")
    }

    func testASleepingAgentIsWokenBeforeConnecting() async throws {
        let http = FakeHTTP { request, _ in
            let path = request.url?.path ?? ""
            if path.hasSuffix("agents.list") {
                return (200, #"{"result":{"data":[{"id":"a1","name":"dev","state":"hibernated"}]}}"#)
            }
            if path.hasSuffix("attention.listForOwner") {
                return (200, #"{"result":{"data":{"items":[]}}}"#)
            }
            if path.hasSuffix("sessionPins.list") {
                return (200, #"{"result":{"data":{"pins":[]}}}"#)
            }
            return (200, #"{"result":{"data":[]}}"#)
        }
        let socket = scriptedAgent()
        let space = workspace(socket, http: http)
        await space.refresh()
        XCTAssertNil(space.loadError)
        XCTAssertEqual(space.agent("a1")?.state, .hibernated)

        let model = SessionModel(workspace: space, agentId: "a1", sessionId: nil)
        await model.open()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertTrue(http.requests.contains { $0.url?.path == "/api/trpc/agents.wake" })
    }

    func testAnUnreachableAgentFailsWithAReasonAndCanRetry() async throws {
        final class Refusing: WebSocketConnector, @unchecked Sendable {
            func connect(_ url: URL) async throws -> WebSocketChannel {
                throw URLError(.cannotConnectToHost)
            }
        }
        let space = Workspace(
            host: host, http: FakeHTTP { _, _ in (200, #"{"result":{"data":[]}}"#) },
            connector: Refusing(), token: { "tok" })
        let model = SessionModel(
            workspace: space, agentId: "a1", sessionId: "s1", sleep: { _ in
                try await Task.sleep(nanoseconds: 60_000_000_000)
            })
        await model.open()
        guard case .offline = model.phase else { return XCTFail("expected to be offline") }
        // Offline is not a dead end: the composer still takes a message.
        model.draft = "hello"
        XCTAssertTrue(model.canSend)
        await model.send()
        XCTAssertEqual(model.transcript.messages.map(\.text), ["hello"])
        XCTAssertEqual(model.outbox.map(\.state), [.waiting])
        model.close()
    }
}
