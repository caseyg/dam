import Foundation

/// The api-server procedures the app calls, typed.
public struct PlatformAPI: Sendable {
    public let trpc: TRPCClient

    public init(host: PlatformHost, http: HTTPTransport, token: @escaping TokenSource) {
        trpc = TRPCClient(baseURL: host.http("/api/trpc"), http: http, token: token)
    }

    public func agents() async throws -> [Agent] {
        try await trpc.query("agents.list")
    }

    public func wake(agentId: String) async throws {
        try await trpc.mutation("agents.wake", input: ["id": .string(agentId)], as: JSONValue.self)
    }

    /// Every Session that asked for the owner's attention, across all their
    /// Agents. Reading it never wakes a sleeping Agent.
    public func attention() async throws -> AttentionList {
        try await trpc.query("attention.listForOwner")
    }

    public func pins() async throws -> [SessionPin] {
        try await trpc.query("sessionPins.list", as: SessionPinList.self).pins
    }

    public func setPinned(_ pinned: Bool, agentId: String, sessionId: String) async throws {
        try await trpc.mutation(
            pinned ? "sessionPins.pin" : "sessionPins.unpin",
            input: ["agentId": .string(agentId), "sessionId": .string(sessionId)],
            as: Empty.self)
    }

    public func pendingApprovals() async throws -> [Approval] {
        try await trpc.query("approvals.listForOwner", input: ["status": "pending"])
    }

    public func answer(_ approval: Approval, with action: ApprovalAction) async throws {
        try await trpc.mutation(
            "approvals.\(action.procedure)", input: ["id": .string(approval.id)],
            as: JSONValue.self)
    }
}
