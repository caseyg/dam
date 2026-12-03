import Foundation

/// The home list: every Session across every Agent, grouped by who has the
/// ball. Built from the attention record and the pending approvals, so
/// drawing it wakes no Agent.
public struct HomeFeed: Equatable, Sendable {
    public struct Row: Identifiable, Equatable, Sendable {
        public let item: AttentionItem
        public let agentName: String
        public let agentState: AgentState
        public let approvals: [Approval]
        public let question: OwnerQuestion?
        public let pinned: Bool

        public var id: String { item.id }
        public var needsYou: Bool { !approvals.isEmpty || question != nil }

        public var title: String {
            let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return title.isEmpty ? "New chat" : title
        }

        /// The row's second line: what waits on the person, else the Agent.
        public var subtitle: String {
            if let approval = approvals.first {
                let more = approvals.count > 1 ? " (+\(approvals.count - 1))" : ""
                return "\(agentName) · \(approval.headline)\(more)"
            }
            if let question { return "\(agentName) · \(question.text)" }
            return agentName
        }
    }

    public enum Section: String, CaseIterable, Sendable {
        case needsYou = "Needs you"
        case pinned = "Pinned"
        case working = "Working"
        case recent = "Recent"
    }

    public private(set) var rows: [Section: [Row]] = [:]
    /// Approvals no listed Session holds, such as a spend limit: shown on
    /// their own in the approvals inbox.
    public private(set) var looseApprovals: [Approval] = []

    public var needsYouCount: Int {
        (rows[.needsYou]?.count ?? 0) + looseApprovals.count
    }

    public var workingCount: Int {
        rows.values.joined().filter { $0.item.working }.count
    }

    public func rows(in section: Section) -> [Row] { rows[section] ?? [] }

    public init(
        agents: [Agent], attention: AttentionList, approvals: [Approval],
        pins: [SessionPin] = [], agentFilter: String? = nil, now: Date = Date()
    ) {
        let agentById = Dictionary(agents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let pinnedIds = Set(pins.map { "\($0.agentId)/\($0.sessionId)" })
        let live = approvals.filter { $0.isLive(now: now) }

        // A pinned Session keeps its row even after the record trimmed it.
        var items = attention.items
        let listed = Set(items.map(\.id))
        items += pins.compactMap(\.item).filter { !listed.contains($0.id) }

        var approvalsBySession: [String: [Approval]] = [:]
        var loose: [Approval] = []
        let itemIds = Set(items.map(\.id))
        for approval in live {
            if let sessionId = approval.sessionId,
                itemIds.contains("\(approval.agentId)/\(sessionId)")
            {
                approvalsBySession["\(approval.agentId)/\(sessionId)", default: []]
                    .append(approval)
            } else {
                loose.append(approval)
            }
        }
        var questionBySession: [String: OwnerQuestion] = [:]
        for question in attention.ownerQuestions {
            guard let sessionId = question.sessionId else { continue }
            questionBySession["\(question.agentId)/\(sessionId)"] = question
        }

        var grouped: [Section: [Row]] = [:]
        for item in items where item.isChat {
            if let agentFilter, item.agentId != agentFilter { continue }
            let agent = agentById[item.agentId]
            let row = Row(
                item: item,
                agentName: agent?.name ?? "Agent",
                agentState: agent?.state ?? .unknown,
                approvals: approvalsBySession[item.id] ?? [],
                question: questionBySession[item.id],
                pinned: pinnedIds.contains(item.id)
            )
            let section: Section =
                row.needsYou ? .needsYou
                : row.pinned ? .pinned
                : item.working ? .working
                : .recent
            grouped[section, default: []].append(row)
        }
        for section in Section.allCases {
            grouped[section]?.sort {
                ($0.item.lastActivity, $1.item.sessionId) > ($1.item.lastActivity, $0.item.sessionId)
            }
        }
        rows = grouped
        looseApprovals = agentFilter == nil ? loose : loose.filter { $0.agentId == agentFilter }
    }
}
