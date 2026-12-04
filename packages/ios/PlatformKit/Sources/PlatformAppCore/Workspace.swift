import Foundation
import Observation
import PlatformKit

/// Everything one signed-in install shows outside a Session: the Agents, the
/// attention record, the pending approvals and the pins, kept fresh by the
/// owner's live events.
@MainActor
@Observable
public final class Workspace {
    public let host: PlatformHost
    public let api: PlatformAPI
    let connector: WebSocketConnector
    let token: TokenSource
    public let cache: LocalCache?

    public private(set) var agents: [Agent] = []
    public private(set) var attention = AttentionList(items: [])
    public private(set) var approvals: [Approval] = []
    public private(set) var pins: [SessionPin] = []
    public private(set) var hasLoaded = false
    /// The signed-in user's id, which seeds the default avatar of an Agent.
    public private(set) var owner: String
    /// The list shown is the one saved last time, not yet refreshed.
    public private(set) var showingSaved = false
    public private(set) var loadError: String?
    /// Set when the server refuses the credentials, so the app signs out.
    public private(set) var signedOut = false
    public var agentFilter: String?

    public init(
        host: PlatformHost, http: HTTPTransport, connector: WebSocketConnector,
        token: @escaping TokenSource, cache: LocalCache? = nil
    ) {
        self.host = host
        self.connector = connector
        self.token = token
        self.cache = cache
        owner = UserDefaults.standard.string(forKey: Self.ownerKey(host)) ?? ""
        api = PlatformAPI(host: host, http: http, token: token)
        if let saved = cache?.home(host: host) {
            agents = saved.agents
            attention = saved.attention
            approvals = saved.approvals
            pins = saved.pins
            hasLoaded = true
            showingSaved = true
        }
    }

    public var feed: HomeFeed {
        HomeFeed(
            agents: agents, attention: attention, approvals: approvals, pins: pins,
            agentFilter: agentFilter)
    }

    public var liveApprovals: [Approval] { approvals.filter { $0.isLive() } }

    /// One Agent's threads, grouped by status.
    /// Grouped once per change of the lists, and again after a short while
    /// so an approval that ran out of time leaves: views ask for this on
    /// every draw, and grouping sorts every thread.
    public func threads(agentId: String) -> AgentThreads {
        let now = Date()
        if grouped.attention != attention || grouped.approvals != approvals || grouped.pins != pins
            || now.timeIntervalSince(grouped.at) > 20
        {
            grouped = Grouped(attention: attention, approvals: approvals, pins: pins, at: now)
        }
        if let known = grouped.threads[agentId] { return known }
        let threads = AgentThreads(
            agentId: agentId, attention: attention, approvals: approvals, pins: pins, now: now)
        grouped.threads[agentId] = threads
        return threads
    }

    /// The newest threads across every Agent, sorted once per change.
    public func recentThreads(limit: Int) -> [AttentionItem] {
        _ = threads(agentId: "")
        if grouped.recents == nil {
            grouped.recents = PlatformAppCore.recentThreads(attention, limit: .max)
        }
        return Array((grouped.recents ?? []).prefix(limit))
    }

    private struct Grouped {
        var attention = AttentionList(items: [])
        var approvals: [Approval] = []
        var pins: [SessionPin] = []
        var at = Date.distantPast
        var threads: [String: AgentThreads] = [:]
        var recents: [AttentionItem]?
    }

    @ObservationIgnored private var grouped = Grouped()

    public func agent(_ id: String) -> Agent? { agents.first { $0.id == id } }

    private static func ownerKey(_ host: PlatformHost) -> String {
        "platform.owner." + host.baseURL.absoluteString
    }

    /// The character an Agent's avatar is drawn as.
    public func avatar(of agent: Agent) -> AvatarCharacter {
        AvatarCharacter(chosen: agent.avatar, owner: owner, name: agent.name)
    }

    public func refresh() async {
        if owner.isEmpty, let token = try? await token(),
            let subject = AvatarCharacter.owner(fromAccessToken: token)
        {
            owner = subject
            UserDefaults.standard.set(subject, forKey: Self.ownerKey(host))
        }
        do {
            async let agents = api.agents()
            async let attention = api.attention()
            async let approvals = api.pendingApprovals()
            async let pins = api.pins()
            let fresh = try await (agents, attention, approvals, pins)
            // An unchanged list is left alone, so nothing redraws for it.
            if self.agents != fresh.0 { self.agents = fresh.0 }
            if self.attention != fresh.1 { self.attention = fresh.1 }
            if self.approvals != fresh.2 { self.approvals = fresh.2 }
            if self.pins != fresh.3 { self.pins = fresh.3 }
            loadError = nil
            hasLoaded = true
            showingSaved = false
            cache?.saveHome(
                SavedHome(
                    agents: self.agents, attention: self.attention, approvals: self.approvals,
                    pins: self.pins, savedAt: Date()),
                host: host)
        } catch {
            note(error)
        }
    }

    /// Follows the owner's live events until cancelled, reconnecting with a
    /// growing delay. An event carries no state, so each one re-reads.
    public func followLiveEvents(
        sleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) async {
        var delay: TimeInterval = 1
        while !Task.isCancelled && !signedOut {
            let stream = LiveEventStream(host: host, connector: connector, token: token)
            do {
                for try await _ in stream.events() {
                    delay = 1
                    await refresh()
                }
            } catch {
                note(error, quietly: true)
            }
            guard (try? await sleep(delay)) != nil else { return }
            delay = min(delay * 2, 30)
        }
    }

    /// The approvals "Deny all" covers: a spending limit is answered on its
    /// own, as in the browser.
    public var deniableApprovals: [Approval] { liveApprovals.filter { $0.type != "spend_limit" } }

    public func denyAll() async {
        let ids = deniableApprovals.map(\.id)
        guard !ids.isEmpty else { return }
        do {
            try await api.dismissApprovals(ids: ids)
            approvals.removeAll { ids.contains($0.id) }
        } catch {
            note(error)
        }
        await refresh()
    }

    /// Renames an Agent. Returns what went wrong, if it did.
    public func rename(_ agent: Agent, to name: String) async -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != agent.name else { return nil }
        do {
            try await api.rename(agentId: agent.id, to: name)
        } catch let error as TRPCError {
            return error.message
        } catch {
            return error.localizedDescription
        }
        await refresh()
        return nil
    }

    /// Gives an Agent another avatar. The new face shows at once and goes
    /// back if the server refuses it. Returns what went wrong, if it did.
    public func setAvatar(_ agent: Agent, to character: AvatarCharacter) async -> String? {
        guard character != avatar(of: agent) else { return nil }
        let before = agents
        if let index = agents.firstIndex(where: { $0.id == agent.id }) {
            agents[index] = Agent(
                id: agent.id, name: agent.name, state: agent.state, error: agent.error,
                avatar: character.rawValue)
        }
        do {
            try await api.setAvatar(agentId: agent.id, to: character)
        } catch {
            agents = before
            return (error as? TRPCError)?.message ?? error.localizedDescription
        }
        await refresh()
        return nil
    }

    public func answer(_ approval: Approval, with action: ApprovalAction) async {
        do {
            try await api.answer(approval, with: action)
            approvals.removeAll { $0.id == approval.id }
        } catch {
            note(error)
        }
        await refresh()
    }

    public func setPinned(_ pinned: Bool, _ row: HomeFeed.Row) async {
        do {
            try await api.setPinned(
                pinned, agentId: row.item.agentId, sessionId: row.item.sessionId)
        } catch {
            note(error)
        }
        await refresh()
    }

    private func note(_ error: Error, quietly: Bool = false) {
        if (error as? AuthError) == .signedOut
            || (error as? TRPCError)?.isUnauthorized == true
        {
            signedOut = true
        } else if !quietly {
            loadError = describe(error)
        }
    }
}

func describe(_ error: Error) -> String {
    switch error {
    case let error as TRPCError: return error.message
    case let error as ACPError: return error.message
    case AuthError.signedOut: return "Your sign-in has ended."
    case AuthError.denied: return "The sign-in was refused."
    case AuthError.expired: return "The sign-in code expired. Try again."
    case AuthError.deviceFlowUnsupported:
        return "This install does not allow device sign-in."
    case AuthError.configUnavailable: return "That address is not an install of the platform."
    case AuthError.server(let message): return message
    default: return error.localizedDescription
    }
}
