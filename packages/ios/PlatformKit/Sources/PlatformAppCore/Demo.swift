import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import PlatformKit

/// A pretend install that lives in memory, for trying the app without one.
/// It answers the same requests a real install answers, over the same two
/// transports, so every screen runs its real code against sample data.
/// Nothing leaves the phone and nothing is kept between launches.
public final class DemoInstall: HTTPTransport, WebSocketConnector, @unchecked Sendable {
    public static let host = PlatformHost("https://demo.invalid")!

    private let lock = NSLock()
    private let started = Date()
    private var agents: [JSONValue]
    private var threads: [JSONValue]
    private var approvals: [JSONValue]
    private var pins: [JSONValue] = []
    private var files: [String: String]
    /// Each thread's history, as the `session/update` frames a load replays.
    private var history: [String: [JSONValue]]
    private var listeners: [DemoSocket] = []
    private var counter = 0

    public init() {
        let now = Date()
        func ago(_ minutes: Double) -> JSONValue { .string(Self.iso(now.addingTimeInterval(-minutes * 60))) }
        agents = [
            ["id": "scout", "name": "Scout", "state": "running", "avatar": "stack"],
            ["id": "builder", "name": "Builder", "state": "running", "avatar": "roller"],
            ["id": "editor", "name": "Editor", "state": "hibernated", "avatar": "wave"],
        ]
        func thread(_ agent: String, _ id: String, _ title: String, created: Double, activity: Double, seen: Double?)
            -> JSONValue
        {
            [
                "agentId": .string(agent), "sessionId": .string(id), "mode": "chat", "type": "regular",
                "title": .string(title), "harness": "claude", "createdAt": ago(created),
                "activityAt": ago(activity), "seenAt": seen.map(ago) ?? .null, "working": false,
            ]
        }
        threads = [
            thread("scout", "reading", "Weekly reading list", created: 190, activity: 12, seen: 60),
            thread("scout", "notes", "Compare three note apps", created: 1500, activity: 1440, seen: 1400),
            thread("builder", "export", "Fix the export button", created: 95, activity: 40, seen: 30),
            thread("builder", "darkmode", "Plan dark mode", created: 3000, activity: 2900, seen: 2800),
            thread("editor", "launch", "Tighten the launch post", created: 4400, activity: 4300, seen: 4200),
        ]
        approvals = [
            [
                "id": "approval-1", "type": "ext_authz", "agentId": "scout", "sessionId": "reading",
                "payload": [
                    "host": "en.wikipedia.org", "method": "GET", "path": "/wiki/Zettelkasten",
                    "reason": "To check a date for the reading list.",
                ],
                "createdAt": ago(12), "expiresAt": .string(Self.iso(now.addingTimeInterval(86_400 * 30))),
                "status": "pending",
            ]
        ]
        files = [
            "README.md": "# Home\n\nThis is a sample agent's home folder. Open a file to read it, and tap Edit to change it.\n",
            "reading-list.md":
                "# Reading list\n\n## This week\n\n- **How to take smart notes**, on writing as thinking\n- **File over app**, on keeping your work in plain files\n- **Calm technology**, on tools that stay out of the way\n\n## Later\n\n- A history of the index card\n",
            "todo.txt": "Check the date on the index card article\nSend the list on Friday\n",
            "notes/note-apps.md":
                "# Three note apps\n\n| App | Files | Sync |\n| --- | --- | --- |\n| One | Plain text | Yours |\n| Two | Database | Theirs |\n| Three | Plain text | Either |\n\nPlain files are the safest choice. They will open in ten years.\n",
        ]
        history = [:]
        history["reading"] = Self.conversation(
            [
                .user("Put together this week's reading list. Three pieces, nothing long."),
                .thought("Looking for short pieces on note-taking and calm software."),
                .tool(id: "t1", title: "Search the web for short essays on note-taking", kind: "search", output: "12 results"),
                .tool(id: "t2", title: "Write reading-list.md", kind: "edit", output: "Wrote 11 lines"),
                .text(
                    "Here is this week's list. Each one takes under ten minutes.\n\n1. **How to take smart notes**, on writing as thinking\n2. **File over app**, on keeping your work in plain files\n3. **Calm technology**, on tools that stay out of the way\n\nI saved it as `reading-list.md`. I would like to check one date on Wikipedia before sending it, and I have asked for your approval."
                ),
            ])
        history["notes"] = Self.conversation(
            [
                .user("Compare three note apps for me. I care about owning my files."),
                .tool(id: "t1", title: "Read notes/note-apps.md", kind: "read", output: "9 lines"),
                .text(
                    "Two of the three keep your notes as plain text files, which you can open with anything. The third keeps them in its own database.\n\nIf owning your files matters most, pick one of the first two. The comparison is in `notes/note-apps.md`."
                ),
            ])
        history["export"] = Self.conversation(
            [
                .user("The export button does nothing on small screens. Can you look?"),
                .plan([("Reproduce the bug", "completed"), ("Find the cause", "completed"), ("Fix it", "completed"), ("Add a test", "in_progress")]),
                .thought("The button is there, but something covers it below 400 points wide."),
                .tool(id: "t1", title: "Run the layout tests", kind: "execute", output: "1 failed, 41 passed"),
                .diff(
                    id: "t2", title: "Edit toolbar.css", path: "toolbar.css", old: ".toolbar { overflow: hidden; }",
                    new: ".toolbar { overflow: visible; flex-wrap: wrap; }"),
                .tool(id: "t3", title: "Run the layout tests", kind: "execute", output: "42 passed"),
                .text(
                    "Found it. The toolbar was hiding anything that did not fit, and on small screens that was the export button.\n\nThe toolbar now wraps onto a second line. All 42 layout tests pass. I am adding a test for narrow screens so it stays fixed."
                ),
            ])
        history["darkmode"] = Self.conversation(
            [
                .user("How much work is dark mode?"),
                .text(
                    "About two days. Most colours already come from one file, so the work is choosing the dark values and checking each screen.\n\nI can start whenever you like."
                ),
            ])
        history["launch"] = Self.conversation(
            [
                .user("Tighten the launch post. Keep my voice."),
                .text(
                    "Done. It is 180 words shorter. I cut the second introduction and two sentences that repeated the headline. Nothing else changed."
                ),
            ])
    }

    // MARK: Models

    private var pairs: [String: JSONValue] = [:]

    private static let startingPair: JSONValue = [
        "harness": "pi", "provider": "curvebender", "model": "curvebender/inkling-small-2",
        "settings": ["thinking": "medium"],
    ]

    private static func model(_ alias: String, _ id: String) -> JSONValue {
        ["name": .string("\(alias)/\(id)"), "upstreamId": .string(id), "harnesses": ["pi"]]
    }

    private static let catalog: JSONValue = [
        "defaultHarness": "pi",
        "modelRouter": true,
        "harnesses": [
            [
                "name": "pi", "harnessConfig": true, "sessionModel": true,
                "sessionSettings": ["thinking"],
                "harnessConfigCatalog": [
                    "options": [
                        [
                            "id": "thinking", "name": "Thinking", "category": "thought_level",
                            "default": "medium",
                            "choices": [
                                ["value": "off", "name": "Off"], ["value": "low", "name": "Low"],
                                ["value": "medium", "name": "Medium"], ["value": "high", "name": "High"],
                            ],
                        ]
                    ]
                ],
            ]
        ],
        "providers": [
            [
                "connectionId": "curvebender", "alias": "curvebender", "template": "curvebender",
                "displayName": "CurveBender", "status": "listed", "listedAt": .null, "harnesses": ["pi"],
                "models": [
                    model("curvebender", "inkling-small-2"), model("curvebender", "inkling-large-2"),
                    model("curvebender", "claude-sonnet-5-5"),
                ],
            ],
            [
                "connectionId": "anthropic", "alias": "anthropic", "template": "anthropic",
                "displayName": "Anthropic", "status": "listed", "listedAt": .null, "harnesses": ["pi"],
                "models": [
                    model("anthropic", "claude-fable-5-2"), model("anthropic", "claude-opus-5-5"),
                    model("anthropic", "claude-sonnet-5-5"), model("anthropic", "claude-haiku-5-5"),
                ],
            ],
        ],
    ]

    // MARK: HTTP

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try? await Task.sleep(nanoseconds: 120_000_000)
        let url = request.url!
        let path = url.absoluteString.components(separatedBy: "/trpc/").last?
            .components(separatedBy: "?").first ?? ""
        var input: JSONValue = .null
        if let body = request.httpBody, let parsed = JSONValue.parse(String(decoding: body, as: UTF8.self)) {
            input = parsed
        } else if let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "input" })?.value, let parsed = JSONValue.parse(query)
        {
            input = parsed
        }
        let body: String
        var status = 200
        if let data = answer(path, input) {
            body = (["result": ["data": data]] as JSONValue).jsonString()
        } else {
            status = 404
            body =
                (["error": ["message": "Not part of the demo.", "data": ["code": "NOT_FOUND", "httpStatus": 404]]]
                as JSONValue).jsonString()
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }

    private func answer(_ procedure: String, _ input: JSONValue) -> JSONValue? {
        lock.lock()
        defer { lock.unlock() }
        let agentId = input["agentId"]?.stringValue ?? input["id"]?.stringValue
        switch procedure {
        case "agents.list": return .array(agents)
        case "agents.wake":
            setAgent(agentId) { $0["state"] = "running" }
            return .object([:])
        case "agents.update":
            setAgent(agentId) {
                if let name = input["name"] { $0["name"] = name }
                if let avatar = input["avatar"] { $0["avatar"] = avatar }
            }
            return .object([:])
        case "attention.listForOwner": return ["items": .array(threads), "ownerQuestions": []]
        case "sessionPins.list": return ["pins": .array(pins)]
        case "sessionPins.pin":
            let sessionId = input["sessionId"]?.stringValue ?? ""
            unpin(agentId, sessionId)
            let item = threads.first { $0["agentId"]?.stringValue == agentId && $0["sessionId"]?.stringValue == sessionId }
            pins.append([
                "agentId": .string(agentId ?? ""), "sessionId": .string(sessionId),
                "pinnedAt": .string(Self.iso(Date())), "item": item ?? .null,
            ])
            return .null
        case "sessionPins.unpin":
            unpin(agentId, input["sessionId"]?.stringValue ?? "")
            return .null
        case "approvals.listForOwner": return .array(approvals)
        case "approvals.approveOnce", "approvals.approvePermanent", "approvals.dismiss", "approvals.denyForever":
            approvals.removeAll { $0["id"]?.stringValue == input["id"]?.stringValue }
            return .object([:])
        case "approvals.dismissMany":
            let ids = Set((input["ids"]?.arrayValue ?? []).compactMap(\.stringValue))
            approvals.removeAll { ids.contains($0["id"]?.stringValue ?? "") }
            return .object([:])
        case "gettingStarted.progress":
            return ["unlocks": .array(AvatarCharacter.allCases.map { ["character": .string($0.rawValue)] })]
        case "files.listDirs":
            return ["results": .array((input["paths"]?.arrayValue ?? []).compactMap(\.stringValue).map(listing))]
        case "files.read":
            guard let path = input["path"]?.stringValue, let content = files[path] else { return nil }
            return [
                "path": .string(path), "content": .string(content), "binary": false,
                "mimeType": path.hasSuffix(".md") ? "text/markdown" : "text/plain",
                "mtimeMs": .double(started.timeIntervalSince1970 * 1000),
            ]
        case "files.write":
            guard let path = input["path"]?.stringValue, let content = input["content"]?.stringValue else {
                return nil
            }
            files[path] = content
            return ["mtimeMs": .double(Date().timeIntervalSince1970 * 1000)]
        case "files.volume":
            return ["freeBytes": .double(7.4e9), "totalBytes": .double(1e10), "full": false]
        case "artifactLibrary.list": return []
        case "connections.agentCatalog": return Self.catalog
        case "harnessConfig.sessionPair": return pairs[agentId ?? ""] ?? Self.startingPair
        case "harnessConfig.rememberSessionPair":
            var pair = input
            if case .object(var object) = pair {
                object["agentId"] = nil
                object["kind"] = nil
                pair = .object(object)
            }
            pairs[agentId ?? ""] = pair
            return .object([:])
        default: return nil
        }
    }

    private func setAgent(_ id: String?, _ change: (inout [String: JSONValue]) -> Void) {
        guard let index = agents.firstIndex(where: { $0["id"]?.stringValue == id }),
            case .object(var fields) = agents[index]
        else { return }
        change(&fields)
        agents[index] = .object(fields)
    }

    private func unpin(_ agentId: String?, _ sessionId: String) {
        pins.removeAll { $0["agentId"]?.stringValue == agentId && $0["sessionId"]?.stringValue == sessionId }
    }

    private func listing(_ path: String) -> JSONValue {
        let prefix = path.isEmpty ? "" : path + "/"
        var names: [String: String] = [:]
        for file in files.keys where file.hasPrefix(prefix) {
            let rest = file.dropFirst(prefix.count).split(separator: "/")
            guard let first = rest.first else { continue }
            names[String(first)] = rest.count > 1 ? "dir" : "file"
        }
        return [
            "path": .string(path), "ok": true,
            "entries": .array(names.sorted { $0.key < $1.key }.map { ["name": .string($0.key), "type": .string($0.value)] }),
        ]
    }

    // MARK: WebSockets

    public func connect(_ url: URL) async throws -> WebSocketChannel {
        let socket = DemoSocket()
        if url.path.hasSuffix("/acp") {
            let agentId = url.pathComponents.dropLast().last ?? ""
            socket.onSend = { [weak self] socket, frame in self?.agent(agentId, socket, frame) }
        } else {
            listen(socket)
            socket.onSend = { socket, frame in
                if frame["method"]?.stringValue == "subscription" {
                    socket.push(["id": 1, "result": ["type": "started"]])
                }
            }
        }
        return socket
    }

    private func listen(_ socket: DemoSocket) {
        lock.lock()
        listeners.removeAll { $0.isClosed }
        listeners.append(socket)
        lock.unlock()
    }

    private func remember(_ frames: [JSONValue], in sessionId: String) {
        lock.lock()
        history[sessionId, default: []].append(contentsOf: frames)
        lock.unlock()
    }

    /// Tells the open home screens that a list changed.
    private func announce(_ topic: String, _ agentId: String) {
        lock.lock()
        let open = listeners.filter { !$0.isClosed }
        lock.unlock()
        for socket in open {
            socket.push(["id": 1, "result": ["type": "data", "data": ["topic": .string(topic), "agentId": .string(agentId)]]])
        }
    }

    /// One frame from the app to a pretend Agent.
    private func agent(_ agentId: String, _ socket: DemoSocket, _ frame: JSONValue) {
        guard let method = frame["method"]?.stringValue else { return }
        let id = frame["id"] ?? .null
        let params = frame["params"] ?? .object([:])
        let sessionId = params["sessionId"]?.stringValue ?? ""
        func result(_ value: JSONValue) { socket.push(["jsonrpc": "2.0", "id": id, "result": value]) }
        switch method {
        case "initialize":
            result(["protocolVersion": 1])
        case "session/new":
            lock.lock()
            counter += 1
            let new = "new-\(counter)"
            history[new] = []
            lock.unlock()
            result(["sessionId": .string(new)])
        case "session/load":
            lock.lock()
            let frames = history[sessionId] ?? []
            lock.unlock()
            for update in frames { socket.push(Self.notification(sessionId, update)) }
            touch(agentId, sessionId, seen: true)
            result(["_meta": ["platform": ["turn": ["inFlight": false], "queue": []]]])
        case "session/prompt":
            let text = params["prompt"]?.arrayValue?.first?["text"]?.stringValue ?? ""
            let promptId = params.at("_meta", "platform", "promptId")?.stringValue ?? UUID().uuidString
            socket.turn?.cancel()
            socket.turn = Task { [weak self] in
                await self?.reply(agentId, sessionId, text, promptId, socket)
                result(["stopReason": "end_turn"])
            }
        case "session/cancel":
            socket.turn?.cancel()
        default:
            if !id.isNull { result(.object([:])) }
        }
    }

    /// Plays one turn: the prompt is taken, the Agent works for a moment,
    /// and a reply streams in.
    private func reply(_ agentId: String, _ sessionId: String, _ text: String, _ promptId: String, _ socket: DemoSocket)
        async
    {
        func pause(_ seconds: Double) async -> Bool {
            (try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))) != nil
        }
        func platform(_ method: String, _ extra: [String: JSONValue] = [:]) {
            var params = extra
            params["sessionId"] = .string(sessionId)
            params["promptId"] = .string(promptId)
            socket.push(["jsonrpc": "2.0", "method": .string(method), "params": .object(params)])
        }
        var said: [JSONValue] = []
        func update(_ value: JSONValue, keep: Bool = true) {
            if keep { said.append(value) }
            socket.push(Self.notification(sessionId, value))
        }
        let user = Self.step(.user(text), messageId: promptId)
        said.append(contentsOf: user)
        addThread(agentId, sessionId, title: text)
        platform("platform/promptAccepted")
        _ = await pause(0.3)
        platform("platform/promptStarted")

        var finished = false
        defer {
            remember(said, in: sessionId)
            platform("platform/turnEnded", ["stopReason": finished ? "end_turn" : "cancelled"])
            touch(agentId, sessionId, seen: true)
        }
        guard await pause(0.6) else { return }
        update(Self.step(.thought("This is the demo, so no real agent is reading. A real one would start working here."))[0])
        guard await pause(0.9) else { return }
        let call = Self.step(.tool(id: "demo-\(promptId)", title: "Look through the sample files", kind: "search", output: "4 files"))
        update(call[0], keep: false)
        guard await pause(1.2) else { return }
        update(call[1], keep: false)
        said.append(contentsOf: call)
        let answer =
            "Thanks for trying the demo. There is no real agent behind this one, so I can only answer with this note.\n\nWith your own DAM install, your message goes to your agent. You would see its steps on the line above, and its reply would arrive here as it writes."
        var whole = ""
        for word in answer.split(separator: " ", omittingEmptySubsequences: false) {
            guard await pause(0.035) else {
                if !whole.isEmpty { said.append(Self.step(.text(whole))[0]) }
                return
            }
            let piece = (whole.isEmpty ? "" : " ") + word
            whole += piece
            update(Self.step(.text(String(piece)))[0], keep: false)
        }
        said.append(Self.step(.text(whole))[0])
        finished = true
    }

    private func addThread(_ agentId: String, _ sessionId: String, title: String) {
        lock.lock()
        let known = threads.contains { $0["sessionId"]?.stringValue == sessionId }
        if !known {
            let now = JSONValue.string(Self.iso(Date()))
            threads.insert(
                [
                    "agentId": .string(agentId), "sessionId": .string(sessionId), "mode": "chat",
                    "type": "regular", "title": .string(String(title.prefix(48))), "harness": "claude",
                    "createdAt": now, "activityAt": now, "seenAt": now, "working": false,
                ], at: 0)
        }
        lock.unlock()
        if !known { announce("attention", agentId) }
    }

    /// Marks a thread as active now, and as read when it is open.
    private func touch(_ agentId: String, _ sessionId: String, seen: Bool) {
        lock.lock()
        var changed = false
        if let index = threads.firstIndex(where: { $0["sessionId"]?.stringValue == sessionId }),
            case .object(var fields) = threads[index]
        {
            let now = JSONValue.string(Self.iso(Date()))
            if seen, fields["seenAt"] != now {
                fields["seenAt"] = now
                changed = true
            }
            threads[index] = .object(fields)
        }
        lock.unlock()
        if changed { announce("attention", agentId) }
    }

    // MARK: Sample conversations

    enum Step {
        case user(String)
        case text(String)
        case thought(String)
        case tool(id: String, title: String, kind: String, output: String)
        case diff(id: String, title: String, path: String, old: String, new: String)
        case plan([(String, String)])
    }

    static func step(_ step: Step, messageId: String? = nil) -> [JSONValue] {
        switch step {
        case .user(let text):
            return [
                [
                    "sessionUpdate": "user_message_chunk", "messageId": .string(messageId ?? UUID().uuidString),
                    "content": ["type": "text", "text": .string(text)],
                ]
            ]
        case .text(let text):
            return [["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": .string(text)]]]
        case .thought(let text):
            return [["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": .string(text)]]]
        case .tool(let id, let title, let kind, let output):
            return [
                [
                    "sessionUpdate": "tool_call", "toolCallId": .string(id), "title": .string(title),
                    "kind": .string(kind), "status": "in_progress",
                ],
                [
                    "sessionUpdate": "tool_call_update", "toolCallId": .string(id), "status": "completed",
                    "content": [["type": "content", "content": ["type": "text", "text": .string(output)]]],
                ],
            ]
        case .diff(let id, let title, let path, let old, let new):
            return [
                [
                    "sessionUpdate": "tool_call", "toolCallId": .string(id), "title": .string(title),
                    "kind": "edit", "status": "completed",
                    "content": [["type": "diff", "path": .string(path), "oldText": .string(old), "newText": .string(new)]],
                ]
            ]
        case .plan(let entries):
            return [
                [
                    "sessionUpdate": "plan",
                    "entries": .array(entries.map { ["content": .string($0.0), "status": .string($0.1), "priority": "medium"] }),
                ]
            ]
        }
    }

    private static func conversation(_ steps: [Step]) -> [JSONValue] {
        steps.flatMap { step($0) }
    }

    private static func notification(_ sessionId: String, _ update: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "method": "session/update", "params": ["sessionId": .string(sessionId), "update": update]]
    }

    private static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

/// A WebSocket whose other end is the demo.
final class DemoSocket: WebSocketChannel, @unchecked Sendable {
    private let lock = NSLock()
    private var inbox: [String] = []
    private var waiter: CheckedContinuation<String, Error>?
    private var closed = false
    var onSend: (@Sendable (DemoSocket, JSONValue) -> Void)?
    var turn: Task<Void, Never>?

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    func send(_ text: String) async throws {
        if isClosed { throw URLError(.networkConnectionLost) }
        if let frame = JSONValue.parse(text) { onSend?(self, frame) }
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if !inbox.isEmpty {
                let next = inbox.removeFirst()
                lock.unlock()
                continuation.resume(returning: next)
            } else if closed {
                lock.unlock()
                continuation.resume(throwing: URLError(.networkConnectionLost))
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    func push(_ value: JSONValue) {
        let text = value.jsonString()
        lock.lock()
        if closed {
            lock.unlock()
        } else if let waiter {
            self.waiter = nil
            lock.unlock()
            waiter.resume(returning: text)
        } else {
            inbox.append(text)
            lock.unlock()
        }
    }

    func close() {
        lock.lock()
        closed = true
        let waiter = self.waiter
        self.waiter = nil
        lock.unlock()
        turn?.cancel()
        waiter?.resume(throwing: URLError(.networkConnectionLost))
    }
}
