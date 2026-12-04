import Foundation
import PlatformKit

/// One Agent's threads (chat Sessions), grouped by who has the ball, for the
/// Agent's overview. Built from the attention record, the pins and the
/// pending approvals, so drawing it wakes no Agent.
public struct AgentThreads: Equatable, Sendable {
    public enum Status: String, CaseIterable, Sendable {
        case waiting = "Waiting on you"
        case working = "Working"
        case recent = "Recent"
    }

    public struct Row: Identifiable, Equatable, Sendable {
        public let item: AttentionItem
        public let status: Status
        public let approvals: [Approval]
        public let question: OwnerQuestion?
        public let pinned: Bool

        public var id: String { item.id }

        public var title: String {
            let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return title.isEmpty ? "New thread" : title
        }

        /// What waits on the person, when something does. The Agent's name
        /// is never repeated: the overview is already the Agent's.
        public var subtitle: String? {
            if let approval = approvals.first {
                let more = approvals.count > 1 ? " (+\(approvals.count - 1))" : ""
                if let detail = approval.detail?.split(separator: "\n").first {
                    return "\(approval.headline): \(detail)\(more)"
                }
                return approval.headline + more
            }
            return question?.text
        }
    }

    public let agentId: String
    public private(set) var groups: [Status: [Row]] = [:]
    /// Approvals of this Agent that belong to no listed thread, such as a
    /// spend limit.
    public let looseApprovals: [Approval]

    public init(
        agentId: String, attention: AttentionList, approvals: [Approval],
        pins: [SessionPin] = [], now: Date = Date()
    ) {
        self.agentId = agentId
        // A pinned thread keeps its row even after the record trimmed it.
        var items = attention.items.filter { $0.agentId == agentId && $0.isChat }
        let listed = Set(items.map(\.id))
        items += pins.compactMap(\.item)
            .filter { $0.agentId == agentId && $0.isChat && !listed.contains($0.id) }
        let pinned = Set(pins.map { "\($0.agentId)/\($0.sessionId)" })

        var bySession: [String: [Approval]] = [:]
        var loose: [Approval] = []
        let ids = Set(items.map(\.id))
        for approval in approvals where approval.agentId == agentId && approval.isLive(now: now) {
            if let sessionId = approval.sessionId, ids.contains("\(agentId)/\(sessionId)") {
                bySession["\(agentId)/\(sessionId)", default: []].append(approval)
            } else {
                loose.append(approval)
            }
        }
        var questions: [String: OwnerQuestion] = [:]
        for question in attention.ownerQuestions where question.agentId == agentId {
            if let sessionId = question.sessionId { questions["\(agentId)/\(sessionId)"] = question }
        }

        for item in items {
            let approvals = bySession[item.id] ?? []
            let question = questions[item.id]
            let status: Status =
                !approvals.isEmpty || question != nil ? .waiting
                : item.working ? .working
                : .recent
            groups[status, default: []].append(
                Row(
                    item: item, status: status, approvals: approvals, question: question,
                    pinned: pinned.contains(item.id)))
        }
        for status in Status.allCases {
            groups[status]?.sort {
                ($0.item.lastActivity, $1.item.sessionId) > ($1.item.lastActivity, $0.item.sessionId)
            }
        }
        looseApprovals = loose
    }

    public func rows(_ status: Status) -> [Row] { groups[status] ?? [] }

    /// Something waits on the person: a thread's approval or question, or
    /// an approval of the Agent's own.
    public var needsYou: Bool { !rows(.waiting).isEmpty || !looseApprovals.isEmpty }

    /// The thread the Agent's screen opens on: the one touched last.
    public var latest: Row? {
        groups.values.joined().max {
            ($0.item.lastActivity, $1.item.sessionId) < ($1.item.lastActivity, $0.item.sessionId)
        }
    }

    /// The pending approvals of one thread, shown in that thread.
    public func approvals(sessionId: String) -> [Approval] {
        groups.values.joined().first { $0.item.sessionId == sessionId }?.approvals ?? []
    }
}

/// The newest threads across every Agent, for the sidebar.
public func recentThreads(_ attention: AttentionList, limit: Int = 8) -> [AttentionItem] {
    Array(
        attention.items.filter(\.isChat)
            .sorted { $0.lastActivity > $1.lastActivity }
            .prefix(limit))
}

/// Which Agent the app opens on: the one picked last, while it still
/// exists, else the one with the newest thread, else the first.
public func agentToOpen(
    remembered: String?, agents: [Agent], attention: AttentionList
) -> Agent? {
    if let remembered, let agent = agents.first(where: { $0.id == remembered }) { return agent }
    let ids = Set(agents.map(\.id))
    if let newest = recentThreads(attention, limit: .max).first(where: { ids.contains($0.agentId) }) {
        return agents.first { $0.id == newest.agentId }
    }
    return agents.first
}

/// The Agent picked last, per install.
public final class RememberedAgent: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(host: PlatformHost, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "platform.agent." + host.baseURL.absoluteString
    }

    public var value: String? {
        get { defaults.string(forKey: key) }
        set { defaults.set(newValue, forKey: key) }
    }
}
