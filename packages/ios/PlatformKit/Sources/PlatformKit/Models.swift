import Foundation

public enum AgentState: String, Codable, Sendable, Equatable {
    case starting
    case preparingWorkspace = "preparing_workspace"
    case running
    case hibernating
    case hibernated
    case overBudget = "over_budget"
    case error
    case unknown

    public var isAwake: Bool { self == .running }
    public var isComingUp: Bool { self == .starting || self == .preparingWorkspace }
}

/// The part of an Agent the app shows. The api-server's view holds far more;
/// unknown fields are ignored so a newer server never breaks the list.
public struct Agent: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let state: AgentState
    public let error: String?
    /// The avatar character picked for the Agent, when one was.
    public let avatar: String?

    enum CodingKeys: String, CodingKey { case id, name, state, error, avatar }

    public init(
        id: String, name: String, state: AgentState, error: String? = nil, avatar: String? = nil
    ) {
        self.id = id
        self.name = name
        self.state = state
        self.error = error
        self.avatar = avatar
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        let raw = try c.decodeIfPresent(String.self, forKey: .state) ?? ""
        state = AgentState(rawValue: raw) ?? .unknown
        error = try c.decodeIfPresent(String.self, forKey: .error)
        avatar = try? c.decodeIfPresent(String.self, forKey: .avatar)
    }
}

/// One Session in the owner's attention record: enough to draw a row and to
/// tell whether it is unread, without waking its Agent.
public struct AttentionItem: Codable, Identifiable, Equatable, Sendable {
    public let agentId: String
    public let sessionId: String
    public let mode: String
    public let type: String
    public let title: String?
    public let harness: String?
    public let createdAt: String
    public let activityAt: String?
    public let seenAt: String?
    public let working: Bool

    public var id: String { "\(agentId)/\(sessionId)" }
    public var isChat: Bool { mode == "chat" }

    public init(
        agentId: String, sessionId: String, mode: String = "chat", type: String = "regular",
        title: String? = nil, harness: String? = nil, createdAt: String,
        activityAt: String? = nil, seenAt: String? = nil, working: Bool = false
    ) {
        self.agentId = agentId
        self.sessionId = sessionId
        self.mode = mode
        self.type = type
        self.title = title
        self.harness = harness
        self.createdAt = createdAt
        self.activityAt = activityAt
        self.seenAt = seenAt
        self.working = working
    }

    /// Unread is derived from two watermarks, as the web UI derives it: the
    /// last activity is newer than the point the Session was last seen.
    public var isUnread: Bool {
        guard let activity = PlatformDate.parse(activityAt) else { return false }
        guard let seen = PlatformDate.parse(seenAt) else { return true }
        return activity > seen
    }

    public var lastActivity: Date {
        PlatformDate.parse(activityAt) ?? PlatformDate.parse(createdAt) ?? .distantPast
    }
}

/// A question a sub-agent waits on, answered in the Session that started it.
public struct OwnerQuestion: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let text: String
    public let askedAt: String
    public let agentId: String
    public let sessionId: String?

    public init(
        id: String, title: String, text: String, askedAt: String, agentId: String,
        sessionId: String?
    ) {
        self.id = id
        self.title = title
        self.text = text
        self.askedAt = askedAt
        self.agentId = agentId
        self.sessionId = sessionId
    }
}

public struct AttentionList: Codable, Equatable, Sendable {
    public let items: [AttentionItem]
    public let ownerQuestions: [OwnerQuestion]

    enum CodingKeys: String, CodingKey { case items, ownerQuestions }

    public init(items: [AttentionItem], ownerQuestions: [OwnerQuestion] = []) {
        self.items = items
        self.ownerQuestions = ownerQuestions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([AttentionItem].self, forKey: .items) ?? []
        ownerQuestions =
            try c.decodeIfPresent([OwnerQuestion].self, forKey: .ownerQuestions) ?? []
    }
}

public struct SessionPin: Codable, Equatable, Sendable {
    public let agentId: String
    public let sessionId: String
    public let pinnedAt: String
    public let item: AttentionItem?
}

struct SessionPinList: Decodable { let pins: [SessionPin] }

/// A decision that waits on the owner.
public struct Approval: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let type: String
    public let agentId: String
    public let sessionId: String?
    public let payload: JSONValue
    public let createdAt: String
    public let expiresAt: String
    public let status: String

    public init(
        id: String, type: String, agentId: String, sessionId: String? = nil,
        payload: JSONValue = .object([:]), createdAt: String, expiresAt: String,
        status: String = "pending"
    ) {
        self.id = id
        self.type = type
        self.agentId = agentId
        self.sessionId = sessionId
        self.payload = payload
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.status = status
    }

    public func isLive(now: Date = Date()) -> Bool {
        status == "pending" && (PlatformDate.parse(expiresAt) ?? .distantPast) > now
    }

    /// What the Agent wants, in a few words.
    public var headline: String {
        switch type {
        case "ext_authz": return "Wants to access the network"
        case "acp_native": return "Wants to run a tool"
        case "spend_limit": return "Reached a spend limit"
        case "egress_proposal": return "Asks for a network rule"
        case "web_search": return "Wants to search the web"
        case "mcp_tool_call": return "Wants to call a tool"
        case "slack_post": return "Wants to post in Slack"
        default: return "Needs your decision"
        }
    }

    /// The specific thing asked for: the address, the tool, the query.
    public var detail: String? {
        switch type {
        case "ext_authz", "egress_proposal":
            guard let host = payload["host"]?.stringValue else { return nil }
            let method = payload["method"]?.stringValue ?? "*"
            let path = payload["path"]?.stringValue ?? ""
            let line = method == "*" ? "\(host)\(path)" : "\(method) \(host)\(path)"
            if let reason = payload["reason"]?.stringValue { return "\(line)\n\(reason)" }
            return line
        case "acp_native":
            return payload["toolName"]?.stringValue
        case "web_search":
            return payload["query"]?.stringValue
        case "mcp_tool_call":
            let tool = payload["tool"]?.stringValue ?? "tool"
            let connection = payload["connectionName"]?.stringValue
            let target = payload["targetLabel"]?.stringValue
            return [connection.map { "\($0): \(tool)" } ?? tool, target]
                .compactMap { $0 }.joined(separator: " → ")
        case "slack_post":
            return [payload["targetLabel"]?.stringValue, payload["text"]?.stringValue]
                .compactMap { $0 }.joined(separator: "\n")
        default:
            return nil
        }
    }

    /// The tool arguments, when the approval holds any.
    public var arguments: JSONValue? {
        payload["args"] ?? payload["arguments"]
    }

    /// The answers this approval takes, in the order the web UI offers them.
    /// A tool approval takes only the answers its harness offered.
    public var actions: [ApprovalAction] {
        let offered: [ApprovalAction]
        switch type {
        case "spend_limit": offered = [.allowOnce]
        case "egress_proposal": offered = [.allowAlways, .deny]
        case "mcp_tool_call", "slack_post": offered = [.allowOnce, .deny]
        default: offered = [.allowOnce, .allowAlways, .deny, .denyAlways]
        }
        guard type == "acp_native" else { return offered }
        let kinds = Set(
            (payload["options"]?.arrayValue ?? []).compactMap { $0["kind"]?.stringValue })
        return offered.filter { kinds.contains($0.acpOptionKind) }
    }
}

public enum ApprovalAction: String, Sendable, CaseIterable {
    case allowOnce, allowAlways, deny, denyAlways

    /// The tRPC procedure under `approvals.` that carries this answer.
    var procedure: String {
        switch self {
        case .allowOnce: return "approveOnce"
        case .allowAlways: return "approvePermanent"
        case .deny: return "dismiss"
        case .denyAlways: return "denyForever"
        }
    }

    var acpOptionKind: String {
        switch self {
        case .allowOnce: return "allow_once"
        case .allowAlways: return "allow_always"
        case .deny: return "reject_once"
        case .denyAlways: return "reject_always"
        }
    }

    public var label: String {
        switch self {
        case .allowOnce: return "Allow once"
        case .allowAlways: return "Always allow"
        case .deny: return "Deny"
        case .denyAlways: return "Always deny"
        }
    }

    public var isDestructive: Bool { self == .deny || self == .denyAlways }

    /// A standing network rule restarts the Agent, so the app confirms it.
    public func needsConfirmation(for approval: Approval) -> Bool {
        (self == .allowAlways || self == .denyAlways)
            && (approval.type == "ext_authz" || approval.type == "egress_proposal")
    }
}
