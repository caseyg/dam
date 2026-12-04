import XCTest
@testable import PlatformKit

private func chunk(_ kind: String, _ text: String, messageId: String? = nil) -> JSONValue {
    var update: [String: JSONValue] = [
        "sessionUpdate": .string(kind),
        "content": ["type": "text", "text": .string(text)],
    ]
    if let messageId { update["messageId"] = .string(messageId) }
    return .object(update)
}

final class TranscriptTests: XCTestCase {
    func testSentPromptIsConfirmedThenAnsweredAsOneStreamedReply() {
        var transcript = Transcript()
        transcript.addLocalPrompt(promptId: "p1", text: "hello")
        XCTAssertTrue(transcript.messages[0].unconfirmed)

        transcript.apply(platform: "platform/promptAccepted", params: ["sessionId": "s", "promptId": "p1", "queued": false])
        XCTAssertFalse(transcript.messages[0].unconfirmed)

        transcript.apply(platform: "platform/promptStarted", params: ["sessionId": "s", "promptId": "p1"])
        // The runtime echoes the prompt under its id: it must not show twice.
        transcript.apply(update: chunk("user_message_chunk", "hello", messageId: "p1"))
        transcript.apply(update: chunk("agent_thought_chunk", "hm"))
        transcript.apply(update: chunk("agent_message_chunk", "Hi "))
        transcript.apply(update: chunk("agent_message_chunk", "there"))

        XCTAssertEqual(transcript.messages.count, 2)
        XCTAssertEqual(transcript.messages[0].text, "hello")
        XCTAssertEqual(transcript.messages[1].text, "Hi there")
        XCTAssertEqual(transcript.messages[1].parts.count, 2)
        XCTAssertTrue(transcript.messages[1].streaming)
        XCTAssertTrue(transcript.turnInFlight)

        transcript.apply(platform: "platform/turnEnded", params: ["sessionId": "s", "promptId": "p1", "stopReason": "end_turn"])
        XCTAssertFalse(transcript.messages[1].streaming)
        XCTAssertFalse(transcript.turnInFlight)
    }

    func testQueuedPromptWaitsAndTheQueueFollowsTheRuntime() {
        var transcript = Transcript()
        transcript.addLocalPrompt(promptId: "p2", text: "also this")
        transcript.apply(platform: "platform/promptAccepted", params: ["sessionId": "s", "promptId": "p2", "queued": true])
        XCTAssertTrue(transcript.messages[0].queued)

        transcript.apply(platform: "platform/queueChanged", params: [
            "sessionId": "s",
            "items": [["promptId": "p2", "blocks": [["type": "text", "text": "also this"]],
                       "queuedAt": "2026-12-03T10:00:00Z", "editable": true]],
        ])
        XCTAssertEqual(transcript.queue.map(\.text), ["also this"])
        XCTAssertTrue(transcript.queue[0].editable)

        transcript.apply(platform: "platform/promptAccepted", params: ["sessionId": "s", "promptId": "p2", "queued": false, "steered": true])
        XCTAssertTrue(transcript.messages[0].steered)
        XCTAssertFalse(transcript.messages[0].queued)
    }

    func testToolCallIsPatchedInPlaceWithOutputAndDiff() {
        var transcript = Transcript()
        transcript.apply(update: chunk("agent_message_chunk", "Editing."))
        transcript.apply(update: ["sessionUpdate": "tool_call", "toolCallId": "t1", "title": "Edit a.swift", "kind": "edit", "status": "pending"])
        transcript.apply(update: [
            "sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed",
            "content": [
                ["type": "content", "content": ["type": "text", "text": "ok"]],
                ["type": "diff", "path": "a.swift", "oldText": "a", "newText": "b"],
            ],
        ])
        transcript.apply(update: chunk("agent_message_chunk", "Done."))

        let parts = transcript.messages[0].parts
        XCTAssertEqual(parts.count, 3)
        guard case .tool(let call) = parts[1] else { return XCTFail("expected a tool part") }
        XCTAssertEqual(call.status, "completed")
        XCTAssertEqual(call.output, "ok")
        XCTAssertEqual(call.diffs, [.init(path: "a.swift", oldText: "a", newText: "b")])
        XCTAssertFalse(call.isRunning)
    }

    func testFailedTurnShowsItsErrorAndStopIsRemembered() {
        var transcript = Transcript()
        transcript.apply(platform: "platform/promptStarted", params: ["sessionId": "s", "promptId": "p"])
        transcript.apply(platform: "platform/turnEnded", params: ["sessionId": "s", "error": ["message": "Provider refused", "details": "401"]])
        XCTAssertEqual(transcript.messages.last?.error, "Provider refused\n401")

        transcript.apply(update: chunk("user_message_chunk", "again", messageId: "p3"))
        transcript.apply(update: chunk("agent_message_chunk", "partial"))
        transcript.apply(platform: "platform/turnEnded", params: ["sessionId": "s", "stopReason": "cancelled"])
        XCTAssertEqual(transcript.messages.last?.stopped, true)
    }

    func testReplayedHistoryLeavesOnlyAnInFlightReplyRunning() {
        var transcript = Transcript()
        transcript.apply(update: chunk("user_message_chunk", "<system-reminder>x</system-reminder>one", messageId: "u1"))
        transcript.apply(update: chunk("agent_message_chunk", "first"))
        transcript.apply(update: chunk("user_message_chunk", "two", messageId: "u2"))
        transcript.apply(update: chunk("agent_message_chunk", "second"))

        var done = transcript
        done.finishLoad(LoadedSession(turnInFlight: false, queue: [], older: nil, steering: nil))
        XCTAssertEqual(done.messages.map(\.text), ["one", "first", "two", "second"])
        XCTAssertEqual(done.messages.map(\.streaming), [false, false, false, false])

        transcript.finishLoad(LoadedSession(turnInFlight: true, queue: [], older: nil, steering: nil))
        XCTAssertEqual(transcript.messages.map(\.streaming), [false, false, false, true])
    }

    func testPlanUpdatesReplaceThePlan() {
        var transcript = Transcript()
        transcript.apply(update: ["sessionUpdate": "plan", "entries": [["content": "a", "status": "pending"]]])
        transcript.apply(update: ["sessionUpdate": "plan", "entries": [["content": "a", "status": "completed"], ["content": "b", "status": "pending"]]])
        XCTAssertEqual(transcript.messages[0].parts.count, 1)
        guard case .plan(_, let entries) = transcript.messages[0].parts[0] else { return XCTFail() }
        XCTAssertEqual(entries.map(\.status), ["completed", "pending"])
    }
}

final class ACPConnectionTests: XCTestCase {
    func testRelayAddress() {
        XCTAssertEqual(
            ACPConnection.url(host: testHost, agentId: "a1", token: "t+k", passive: true).absoluteString,
            "wss://dam.example.com/api/agents/a1/acp?token=t%2Bk&passive=1")
    }

    func testLoadReplaysHistoryThenAnswersWithTurnState() async throws {
        let socket = FakeSocket()
        socket.onSend = { socket, frame, _ in
            guard let frame, let id = frame["id"] else { return }
            switch frame["method"]?.stringValue {
            case "initialize":
                socket.push(["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": 1]])
            case "session/load":
                socket.push(["jsonrpc": "2.0", "method": "session/update", "params": [
                    "sessionId": "s1",
                    "update": ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "hi"]],
                    "_meta": ["platform": ["at": "2026-12-03T10:00:00Z"]],
                ]])
                socket.push(["jsonrpc": "2.0", "id": id, "result": ["_meta": ["platform": [
                    "turn": ["inFlight": true], "clipped": ["older": "cur"],
                    "queue": [["promptId": "q", "blocks": [["type": "text", "text": "next"]], "queuedAt": "", "editable": true]],
                ]]]])
            default: break
            }
        }
        let connection = ACPConnection(channel: socket)
        await connection.start()
        try await connection.initialize()
        let loaded = try await connection.loadSession("s1")

        XCTAssertTrue(loaded.turnInFlight)
        XCTAssertEqual(loaded.older, "cur")
        XCTAssertEqual(loaded.queue.map(\.text), ["next"])
        let load = socket.sentJSON.first { $0["method"] == "session/load" }
        XCTAssertEqual(load?.at("params", "_meta", "platform", "tail"), true)

        var iterator = connection.events.makeAsyncIterator()
        guard case .sessionUpdate(let sessionId, let update, _)? = await iterator.next() else {
            return XCTFail("expected the replayed update")
        }
        XCTAssertEqual(sessionId, "s1")
        XCTAssertEqual(update.at("content", "text"), "hi")
        guard case .sessionLoaded(let loadedId, let settled)? = await iterator.next() else {
            return XCTFail("expected the load to settle after its replay")
        }
        XCTAssertEqual(loadedId, "s1")
        XCTAssertTrue(settled.turnInFlight)
    }

    func testPermissionPromptIsSurfacedAndAnsweredUnderItsId() async throws {
        let socket = FakeSocket()
        let connection = ACPConnection(channel: socket)
        await connection.start()
        socket.push(["jsonrpc": "2.0", "id": "srv-7", "method": "session/request_permission", "params": [
            "sessionId": "s1",
            "toolCall": ["toolCallId": "t1", "title": "Run rm -rf build", "rawInput": ["command": "rm -rf build"]],
            "options": [["optionId": "allow", "name": "Allow", "kind": "allow_once"],
                        ["optionId": "deny", "name": "Deny", "kind": "reject_once"]],
        ]])
        // The platform's file callbacks are answered without a person.
        socket.push(["jsonrpc": "2.0", "id": 9, "method": "fs/read_text_file", "params": [:]])

        var iterator = connection.events.makeAsyncIterator()
        guard case .permissionRequest(let request)? = await iterator.next() else {
            return XCTFail("expected a permission request")
        }
        XCTAssertEqual(request.title, "Run rm -rf build")
        XCTAssertEqual(request.options.map(\.isAllow), [true, false])

        try await connection.answer(request, optionId: "allow")
        let answer = socket.sentJSON.first { $0["id"] == "srv-7" }
        XCTAssertEqual(answer?.at("result", "outcome"), ["outcome": "selected", "optionId": "allow"])
        try await waitUntil { socket.sentJSON.contains { $0["id"] == 9 } }
        XCTAssertEqual(socket.sentJSON.first { $0["id"] == 9 }?.at("result", "content"), "")
    }

    func testPromptCarriesItsIdAndErrorsAndCloseReachTheCaller() async throws {
        let socket = FakeSocket()
        socket.onSend = { socket, frame, _ in
            guard let frame, let id = frame["id"], frame["method"] == "session/prompt" else { return }
            socket.push(["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": "prompt queue full"]])
        }
        let connection = ACPConnection(channel: socket)
        await connection.start()
        do {
            try await connection.prompt(sessionId: "s1", text: "go", promptId: "p1")
            XCTFail("expected an error")
        } catch let error as ACPError {
            XCTAssertEqual(error.message, "prompt queue full")
        }
        let sent = socket.sentJSON.first { $0["method"] == "session/prompt" }
        XCTAssertEqual(sent?.at("params", "_meta", "platform", "promptId"), "p1")
        XCTAssertEqual(sent?.at("params", "prompt"), [["type": "text", "text": "go"]])

        socket.onSend = nil
        async let pending = connection.request("session/list", ["cwd": "."])
        try await waitUntil { socket.sentJSON.contains { $0["method"] == "session/list" } }
        socket.close()
        do {
            _ = try await pending
            XCTFail("expected the close to fail the request")
        } catch {
            XCTAssertEqual(error as? ACPError, .closed)
        }
    }
}

func waitUntil(_ condition: @escaping () -> Bool) async throws {
    for _ in 0..<200 {
        if condition() { return }
        try await Task.sleep(nanoseconds: 5_000_000)
    }
    XCTFail("condition never held")
}

final class HomeFeedTests: XCTestCase {
    func testSessionsAreGroupedByWhoHasTheBall() {
        let now = PlatformDate.parse("2026-12-03T12:00:00Z")!
        let agents = [Agent(id: "a1", name: "dev", state: .running), Agent(id: "a2", name: "ops", state: .hibernated)]
        func item(_ agent: String, _ session: String, at: String, working: Bool = false, seen: String? = nil, mode: String = "chat") -> AttentionItem {
            AttentionItem(agentId: agent, sessionId: session, mode: mode, title: session, createdAt: at, activityAt: at, seenAt: seen, working: working)
        }
        let attention = AttentionList(items: [
            item("a1", "blocked", at: "2026-12-03T09:00:00Z", working: true),
            item("a1", "busy", at: "2026-12-03T11:00:00Z", working: true),
            item("a2", "old", at: "2026-12-01T10:00:00Z", seen: "2026-12-02T00:00:00Z"),
            item("a2", "fresh", at: "2026-12-03T10:00:00Z"),
            item("a2", "kept", at: "2026-11-01T10:00:00Z"),
            item("a1", "term", at: "2026-12-03T11:30:00Z", mode: "terminal"),
        ])
        let approvals = [
            Approval(id: "ap1", type: "acp_native", agentId: "a1", sessionId: "blocked", createdAt: "", expiresAt: "2026-12-03T13:00:00Z"),
            Approval(id: "gone", type: "ext_authz", agentId: "a1", sessionId: "busy", createdAt: "", expiresAt: "2026-12-03T11:00:00Z"),
            Approval(id: "spend", type: "spend_limit", agentId: "a2", createdAt: "", expiresAt: "2026-12-03T13:00:00Z"),
        ]
        let pins = [SessionPin(agentId: "a2", sessionId: "kept", pinnedAt: "", item: nil)]
        let feed = HomeFeed(agents: agents, attention: attention, approvals: approvals, pins: pins, now: now)

        XCTAssertEqual(feed.rows(in: .needsYou).map(\.item.sessionId), ["blocked"])
        XCTAssertEqual(feed.rows(in: .needsYou)[0].subtitle, "dev · Wants to run a tool")
        XCTAssertEqual(feed.rows(in: .pinned).map(\.item.sessionId), ["kept"])
        XCTAssertEqual(feed.rows(in: .working).map(\.item.sessionId), ["busy"])
        XCTAssertEqual(feed.rows(in: .recent).map(\.item.sessionId), ["fresh", "old"])
        XCTAssertEqual(feed.rows(in: .recent).map(\.item.isUnread), [true, false])
        XCTAssertEqual(feed.looseApprovals.map(\.id), ["spend"])
        XCTAssertEqual(feed.needsYouCount, 2)
        XCTAssertEqual(feed.workingCount, 2)

        let filtered = HomeFeed(agents: agents, attention: attention, approvals: approvals, pins: pins, agentFilter: "a1", now: now)
        XCTAssertEqual(filtered.rows(in: .recent).count, 0)
        XCTAssertEqual(filtered.looseApprovals.count, 0)
    }
}
