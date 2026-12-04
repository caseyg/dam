import Foundation

public struct ToolCall: Identifiable, Codable, Equatable, Sendable {
    public struct Diff: Codable, Equatable, Sendable {
        public let path: String
        public let oldText: String?
        public let newText: String
    }

    public let id: String
    public var title: String
    public var kind: String?
    public var status: String
    public var output: String
    public var diffs: [Diff]
    public var input: JSONValue?

    public var isRunning: Bool { status == "pending" || status == "in_progress" }
    public var failed: Bool { status == "failed" }
}

public struct PlanEntry: Codable, Equatable, Sendable {
    public let content: String
    public let status: String
}

public enum TranscriptPart: Identifiable, Codable, Equatable, Sendable {
    case text(id: Int, String)
    case thought(id: Int, String)
    case tool(ToolCall)
    case plan(id: Int, [PlanEntry])

    var number: Int? {
        switch self {
        case .text(let id, _), .thought(let id, _), .plan(let id, _): return id
        case .tool: return nil
        }
    }

    public var id: String {
        switch self {
        case .text(let id, _): return "text-\(id)"
        case .thought(let id, _): return "thought-\(id)"
        case .tool(let call): return "tool-\(call.id)"
        case .plan(let id, _): return "plan-\(id)"
        }
    }
}

public struct TranscriptMessage: Identifiable, Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }

    public let id: String
    public let role: Role
    public var parts: [TranscriptPart] = []
    /// An assistant reply still being written.
    public var streaming = false
    /// A sent prompt the runtime has not confirmed it holds yet.
    public var unconfirmed = false
    /// A prompt waiting behind the running turn.
    public var queued = false
    public var steered = false
    /// A reply the person stopped.
    public var stopped = false
    /// What went wrong, for a reply whose turn ended in an error.
    public var error: String?
    public var promptId: String?
    public var at: String?
    /// A prompt typed here, whose text the runtime's echo replaces.
    var sentHere = false

    public var text: String {
        parts.compactMap {
            if case .text(_, let text) = $0 { return text }
            return nil
        }.joined()
    }
}

public struct QueuedPrompt: Identifiable, Equatable, Sendable {
    public let promptId: String?
    public let text: String
    public let editable: Bool
    public let steering: Bool

    public var id: String { promptId ?? text }

    static func list(_ value: JSONValue?) -> [QueuedPrompt] {
        (value?.arrayValue ?? []).map { item in
            QueuedPrompt(
                promptId: item["promptId"]?.stringValue,
                text: (item["blocks"]?.arrayValue ?? [])
                    .compactMap { $0["text"]?.stringValue }.joined(separator: "\n"),
                editable: item["editable"]?.boolValue ?? false,
                steering: item["steering"]?.boolValue ?? false)
        }
    }
}

/// A Session's conversation, built by folding the runtime's frames. It is a
/// reduced port of the web UI's session projection: the same frames give the
/// same messages, without the web-only parts (forms, attachments, rewinds).
public struct Transcript: Equatable, Sendable {
    public private(set) var messages: [TranscriptMessage] = []
    public private(set) var queue: [QueuedPrompt] = []
    /// Whether the Agent is working on a turn right now.
    public private(set) var turnInFlight = false
    private var nextPartId = 0

    public init() {}

    public var isEmpty: Bool { messages.isEmpty }

    // MARK: Local actions

    /// Shows a prompt the person just sent, before the runtime confirms it.
    public mutating func addLocalPrompt(promptId: String, text: String) {
        guard userIndex(promptId) == nil else { return }
        var message = TranscriptMessage(id: promptId, role: .user)
        message.parts = [.text(id: takePartId(), text)]
        message.unconfirmed = true
        message.sentHere = true
        message.promptId = promptId
        messages.append(message)
    }

    /// Marks a prompt the runtime is known to hold, for a runtime that
    /// answered it without reporting delivery or echoing it.
    public mutating func confirmLocalPrompt(promptId: String) {
        guard let index = userIndex(promptId) else { return }
        messages[index].unconfirmed = false
    }

    /// Marks a prompt that never reached the runtime.
    public mutating func failLocalPrompt(promptId: String, reason: String) {
        guard let index = messages.firstIndex(where: { $0.id == promptId }) else { return }
        messages[index].unconfirmed = false
        messages[index].error = reason
    }

    /// Settles a replayed history: only the last reply may still be running.
    public mutating func finishLoad(_ loaded: LoadedSession) {
        queue = loaded.queue
        turnInFlight = loaded.turnInFlight
        let last = messages.indices.last
        for index in messages.indices where messages[index].role == .assistant {
            messages[index].streaming = loaded.turnInFlight && index == last
        }
    }

    public mutating func reset() {
        self = Transcript()
    }

    /// Shows a saved tail before the live history arrives. Nothing in it is
    /// still running: the live load says what is.
    public mutating func restore(_ saved: [TranscriptMessage]) {
        self = Transcript()
        messages = saved
        for index in messages.indices { messages[index].streaming = false }
        nextPartId = saved.flatMap(\.parts).compactMap(\.number).max() ?? 0
    }

    /// Puts a prompt that failed back to waiting, for a retry.
    public mutating func retryLocalPrompt(promptId: String) {
        guard let index = userIndex(promptId) else { return }
        messages[index].error = nil
        messages[index].unconfirmed = true
    }

    /// Takes a prompt the runtime never got out of the conversation.
    public mutating func removeLocalPrompt(promptId: String) {
        messages.removeAll { $0.role == .user && $0.id == promptId }
    }

    /// The newest messages, trimmed for keeping on disk: long tool output is
    /// cut, since the live load brings it back in full.
    public func tail(_ count: Int, maxOutput: Int = 2000) -> [TranscriptMessage] {
        messages.suffix(count).map { message in
            var message = message
            message.parts = message.parts.map { part in
                guard case .tool(var call) = part, call.output.count > maxOutput else { return part }
                call.output = String(call.output.prefix(maxOutput)) + "\n…"
                return .tool(call)
            }
            return message
        }
    }

    // MARK: Frames

    /// Folds one `session/update`.
    public mutating func apply(update: JSONValue, meta: JSONValue? = nil) {
        let at = meta?.at("platform", "at")?.stringValue
        switch update["sessionUpdate"]?.stringValue {
        case "user_message_chunk": applyUserChunk(update, at: at)
        case "agent_message_chunk": applyAgentChunk(update, thought: false, at: at)
        case "agent_thought_chunk": applyAgentChunk(update, thought: true, at: at)
        case "tool_call": applyToolCall(update, at: at)
        case "tool_call_update": applyToolCallUpdate(update)
        case "plan": applyPlan(update, at: at)
        default: break
        }
    }

    /// Folds one `platform/*` notification.
    public mutating func apply(platform method: String, params: JSONValue) {
        let promptId = params["promptId"]?.stringValue
        switch method {
        case "platform/promptAccepted":
            guard let promptId, let index = userIndex(promptId) else { return }
            messages[index].unconfirmed = false
            messages[index].queued = params["queued"]?.boolValue ?? false
            if params["steered"]?.boolValue == true {
                messages[index].steered = true
                messages[index].queued = false
            }
        case "platform/promptStarted":
            if let promptId, let index = userIndex(promptId) {
                messages[index].unconfirmed = false
                messages[index].queued = false
            }
            turnInFlight = true
            closeActiveAssistant()
            var reply = TranscriptMessage(id: UUID().uuidString, role: .assistant)
            reply.streaming = true
            reply.promptId = promptId
            messages.append(reply)
        case "platform/turnStarted":
            turnInFlight = true
        case "platform/turnEnded":
            turnInFlight = false
            let index =
                messages.lastIndex { $0.role == .assistant && $0.streaming }
                ?? messages.lastIndex { $0.role == .assistant }
            if let index {
                messages[index].streaming = false
                messages[index].stopped = params["stopReason"]?.stringValue == "cancelled"
                if let error = params["error"] {
                    messages[index].error =
                        [error["message"]?.stringValue, error["details"]?.stringValue]
                        .compactMap { $0 }.joined(separator: "\n")
                }
            } else if let error = params.at("error", "message")?.stringValue {
                var reply = TranscriptMessage(id: UUID().uuidString, role: .assistant)
                reply.error = error
                messages.append(reply)
            }
            messages.removeAll { $0.role == .assistant && $0.parts.isEmpty && $0.error == nil }
            for index in messages.indices where messages[index].role == .assistant {
                messages[index].streaming = false
            }
        case "platform/queueChanged":
            queue = QueuedPrompt.list(params["items"])
        case "platform/sessionReset":
            reset()
        default:
            break
        }
    }

    // MARK: Folding

    private mutating func takePartId() -> Int {
        nextPartId += 1
        return nextPartId
    }

    private func userIndex(_ promptId: String) -> Int? {
        messages.firstIndex { $0.role == .user && $0.id == promptId }
    }

    private mutating func closeActiveAssistant() {
        guard let last = messages.indices.last, messages[last].role == .assistant else { return }
        messages[last].streaming = false
        if messages[last].parts.isEmpty && messages[last].error == nil {
            messages.removeLast()
        }
    }

    /// The reply the next agent output lands in: the last message when it is
    /// the Agent's, else a new one.
    private mutating func activeAssistantIndex(at: String?) -> Int {
        if let last = messages.indices.last, messages[last].role == .assistant,
            messages[last].error == nil
        {
            messages[last].streaming = true
            return last
        }
        var reply = TranscriptMessage(id: UUID().uuidString, role: .assistant)
        reply.streaming = true
        reply.at = at
        messages.append(reply)
        return messages.count - 1
    }

    private mutating func applyUserChunk(_ update: JSONValue, at: String?) {
        // A queued prompt is drawn from the queue, not the conversation.
        if update.at("_meta", "queued")?.boolValue == true { return }
        guard update.at("content", "type")?.stringValue == "text",
            let raw = update.at("content", "text")?.stringValue
        else { return }
        let text = Self.stripPlumbing(raw)
        guard !text.isEmpty else { return }
        let messageId = update["messageId"]?.stringValue

        if let messageId, let index = messages.firstIndex(where: { $0.id == messageId }) {
            if messages[index].sentHere {
                messages[index].parts = [.text(id: takePartId(), text)]
                messages[index].sentHere = false
                messages[index].unconfirmed = false
            } else {
                appendText(text, thought: false, to: index)
            }
            return
        }
        closeActiveAssistant()
        var message = TranscriptMessage(id: messageId ?? UUID().uuidString, role: .user)
        message.parts = [.text(id: takePartId(), text)]
        message.at = at
        message.steered = update.at("_meta", "steered")?.boolValue ?? false
        messages.append(message)
    }

    private mutating func applyAgentChunk(_ update: JSONValue, thought: Bool, at: String?) {
        guard update.at("content", "type")?.stringValue == "text",
            let text = update.at("content", "text")?.stringValue, !text.isEmpty
        else { return }
        let index = activeAssistantIndex(at: at)
        appendText(text, thought: thought, to: index)
    }

    private mutating func appendText(_ text: String, thought: Bool, to index: Int) {
        switch (messages[index].parts.last, thought) {
        case (.text(let id, let existing)?, false):
            messages[index].parts[messages[index].parts.count - 1] = .text(id: id, existing + text)
        case (.thought(let id, let existing)?, true):
            messages[index].parts[messages[index].parts.count - 1] =
                .thought(id: id, existing + text)
        default:
            let id = takePartId()
            messages[index].parts.append(thought ? .thought(id: id, text) : .text(id: id, text))
        }
    }

    private func toolLocation(_ toolCallId: String) -> (message: Int, part: Int)? {
        for message in messages.indices.reversed() {
            for part in messages[message].parts.indices {
                if case .tool(let call) = messages[message].parts[part], call.id == toolCallId {
                    return (message, part)
                }
            }
        }
        return nil
    }

    private mutating func applyToolCall(_ update: JSONValue, at: String?) {
        guard let toolCallId = update["toolCallId"]?.stringValue else { return }
        if toolLocation(toolCallId) != nil {
            applyToolCallUpdate(update)
            return
        }
        let (output, diffs) = Self.toolContent(update["content"])
        let call = ToolCall(
            id: toolCallId,
            title: update["title"]?.stringValue ?? "Tool",
            kind: update["kind"]?.stringValue,
            status: update["status"]?.stringValue ?? "pending",
            output: output,
            diffs: diffs,
            input: update["rawInput"])
        let index = activeAssistantIndex(at: at)
        messages[index].parts.append(.tool(call))
    }

    private mutating func applyToolCallUpdate(_ update: JSONValue) {
        guard let toolCallId = update["toolCallId"]?.stringValue,
            let location = toolLocation(toolCallId),
            case .tool(var call) = messages[location.message].parts[location.part]
        else { return }
        if let title = update["title"]?.stringValue { call.title = title }
        if let kind = update["kind"]?.stringValue { call.kind = kind }
        if let status = update["status"]?.stringValue { call.status = status }
        if let input = update["rawInput"], !input.isNull { call.input = input }
        if let content = update["content"], !content.isNull {
            let (output, diffs) = Self.toolContent(content)
            if !output.isEmpty { call.output = output }
            if !diffs.isEmpty { call.diffs = diffs }
        }
        messages[location.message].parts[location.part] = .tool(call)
    }

    private mutating func applyPlan(_ update: JSONValue, at: String?) {
        let entries = (update["entries"]?.arrayValue ?? []).compactMap { entry -> PlanEntry? in
            guard let content = entry["content"]?.stringValue else { return nil }
            return PlanEntry(content: content, status: entry["status"]?.stringValue ?? "pending")
        }
        guard !entries.isEmpty else { return }
        let index = activeAssistantIndex(at: at)
        // A plan update replaces the turn's plan where it first appeared.
        if let part = messages[index].parts.firstIndex(where: {
            if case .plan = $0 { return true }
            return false
        }), case .plan(let id, _) = messages[index].parts[part] {
            messages[index].parts[part] = .plan(id: id, entries)
        } else {
            messages[index].parts.append(.plan(id: takePartId(), entries))
        }
    }

    static func toolContent(_ value: JSONValue?) -> (output: String, diffs: [ToolCall.Diff]) {
        var output: [String] = []
        var diffs: [ToolCall.Diff] = []
        for block in value?.arrayValue ?? [] {
            switch block["type"]?.stringValue {
            case "diff":
                guard let path = block["path"]?.stringValue,
                    let newText = block["newText"]?.stringValue
                else { continue }
                diffs.append(
                    .init(path: path, oldText: block["oldText"]?.stringValue, newText: newText))
            case "content":
                if let text = block.at("content", "text")?.stringValue, !text.isEmpty {
                    output.append(text)
                }
            default:
                continue
            }
        }
        return (output.joined(separator: "\n"), diffs)
    }

    /// The tags the platform and the harness wrap around a turn to frame it
    /// for the Agent. A person's message is shown without them.
    static let plumbingTags = [
        "continued-from", "how-to-respond", "addressed-to-you", "reading-along",
        "network-access", "permission-check", "agent-owner", "attached-files",
        "turn-undelivered", "turn-interrupted", "turn-continued", "chat-form-check",
        "system-reminder", "task-notification", "agent-message", "command-name",
        "command-message", "command-args", "local-command-stdout", "local-command-stderr",
        "local-command-caveat", "user-prompt-submit-hook",
    ]

    static func stripPlumbing(_ text: String) -> String {
        var result = text
        for tag in plumbingTags {
            let pattern = "<\(tag)(\\s[^>]*)?>[\\s\\S]*?</\(tag)>"
            result = result.replacingOccurrences(
                of: pattern, with: "", options: .regularExpression)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
