import Foundation
import Observation
import PlatformKit

/// One open conversation: its connection to the Agent, its transcript, and
/// what the composer can do right now.
@MainActor
@Observable
public final class SessionModel {
    public enum Phase: Equatable {
        case idle
        case connecting
        /// The Agent was asleep and is booting.
        case waking
        case ready
        case failed(String)
    }

    public let agentId: String
    public private(set) var sessionId: String?
    public private(set) var phase: Phase = .idle
    public private(set) var transcript = Transcript()
    public private(set) var permissions: [PermissionRequest] = []
    public private(set) var sendError: String?
    public var draft = ""

    private let workspace: Workspace
    private var connection: ACPConnection?
    private var reader: Task<Void, Never>?
    private let wakeAttempts: Int
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        workspace: Workspace, agentId: String, sessionId: String?,
        wakeAttempts: Int = 45,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.workspace = workspace
        self.agentId = agentId
        self.sessionId = sessionId
        self.wakeAttempts = wakeAttempts
        self.sleep = sleep
    }

    public var isWorking: Bool { transcript.turnInFlight }
    public var canSend: Bool {
        phase == .ready && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Connects and, for an existing Session, loads its newest history. A
    /// sleeping Agent is woken first, and the relay retried while it boots.
    public func open() async {
        guard phase == .idle || isFailed else { return }
        phase = .connecting
        transcript.reset()
        permissions = []
        do {
            let connection = try await connect()
            self.connection = connection
            follow(connection)
            if let sessionId {
                _ = try await connection.loadSession(sessionId)
            }
            phase = .ready
        } catch {
            teardown()
            phase = .failed(describe(error))
        }
    }

    public func close() {
        teardown()
        phase = .idle
    }

    /// Sends the draft. In a new chat this opens the Session first. The
    /// prompt shows at once and is confirmed when the runtime accepts it.
    public func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .ready, !text.isEmpty, let connection else { return }
        draft = ""
        sendError = nil
        let promptId = UUID().uuidString
        do {
            if sessionId == nil { sessionId = try await connection.newSession() }
            guard let sessionId else { return }
            transcript.addLocalPrompt(promptId: promptId, text: text)
            try await connection.prompt(sessionId: sessionId, text: text, promptId: promptId)
        } catch {
            let reason = describe(error)
            transcript.failLocalPrompt(promptId: promptId, reason: reason)
            if transcript.messages.contains(where: { $0.id == promptId }) == false {
                draft = text
            }
            sendError = reason
        }
    }

    public func stop() async {
        guard let connection, let sessionId else { return }
        try? await connection.cancel(sessionId: sessionId)
    }

    /// Takes a waiting prompt out of the queue and back into the composer.
    public func takeBack(_ queued: QueuedPrompt) async {
        guard let connection, let sessionId, let promptId = queued.promptId else { return }
        do {
            try await connection.removeQueued(sessionId: sessionId, promptId: promptId)
            if draft.isEmpty { draft = queued.text }
        } catch {
            sendError = describe(error)
        }
    }

    /// Sends a waiting prompt into the running turn.
    public func sendNow(_ queued: QueuedPrompt) async {
        guard let connection, let sessionId, let promptId = queued.promptId else { return }
        do {
            try await connection.steerQueued(sessionId: sessionId, promptId: promptId)
        } catch {
            sendError = describe(error)
        }
    }

    public func answer(_ request: PermissionRequest, optionId: String?) async {
        guard let connection else { return }
        do {
            try await connection.answer(request, optionId: optionId)
            permissions.removeAll { $0.id == request.id }
        } catch {
            sendError = describe(error)
        }
    }

    private var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    private func connect() async throws -> ACPConnection {
        var lastError: Error = ACPError.closed
        // An Agent that is awake gets a few tries; one that is booting is
        // retried for as long as a wake may take.
        let asleep = workspace.agent(agentId)?.state.isAwake == false
        if asleep {
            phase = .waking
            try? await workspace.api.wake(agentId: agentId)
        }
        for _ in 0..<(asleep ? max(wakeAttempts, 1) : 3) {
            do {
                let url = ACPConnection.url(
                    host: workspace.host, agentId: agentId, token: try await workspace.token())
                let channel = try await workspace.connector.connect(url)
                let connection = ACPConnection(channel: channel)
                await connection.start()
                try await connection.initialize()
                return connection
            } catch let error as AuthError {
                throw error
            } catch {
                lastError = error
                try await sleep(2)
            }
        }
        throw lastError
    }

    private func follow(_ connection: ACPConnection) {
        reader = Task { [weak self] in
            for await event in connection.events {
                guard let self else { return }
                self.handle(event)
            }
        }
    }

    private func handle(_ event: ACPEvent) {
        switch event {
        case .sessionUpdate(let id, let update, let meta):
            guard id == sessionId else { return }
            transcript.apply(update: update, meta: meta)
        case .platform(let method, let params):
            guard params["sessionId"]?.stringValue == sessionId else { return }
            transcript.apply(platform: method, params: params)
        case .sessionLoaded(let id, let loaded):
            guard id == sessionId else { return }
            transcript.finishLoad(loaded)
        case .permissionRequest(let request):
            guard request.sessionId == sessionId else { return }
            permissions.append(request)
        case .closed:
            connection = nil
            if phase == .ready { phase = .failed("The connection to the agent closed.") }
        }
    }

    private func teardown() {
        reader?.cancel()
        reader = nil
        let closing = connection
        connection = nil
        Task { await closing?.close() }
    }
}
