import Foundation
import Observation
import PlatformKit

/// One open conversation: its connection to the Agent, its transcript, and
/// what the composer can do right now.
///
/// It works offline first. Opening shows the Session's saved messages at
/// once and connects behind them; a lost connection is retried with a
/// growing delay for as long as the Session is open. The composer never
/// waits: a message goes into a saved outbox and is sent, in order, once
/// the Agent is connected.
@MainActor
@Observable
public final class SessionModel {
    public enum Phase: Equatable {
        case idle
        case connecting
        /// The Agent was asleep and is booting.
        case waking
        case ready
        /// Not connected. It tries again on its own unless the sign-in
        /// ended; the reason is the last failure's.
        case offline(String)
    }

    public let agentId: String
    public private(set) var sessionId: String?
    public let title: String?
    public private(set) var phase: Phase = .idle
    public private(set) var transcript = Transcript()
    /// The transcript is the saved one, not yet replaced by the live history.
    public private(set) var showingSaved = false
    public private(set) var outbox: [OutboxItem] = []
    public private(set) var permissions: [PermissionRequest] = []
    public private(set) var sendError: String?
    /// What the composer's model menu offers; nil until the Agent's models
    /// are known.
    public private(set) var modelMenu: ModelMenu?
    public var draft = ""

    private let workspace: Workspace
    private var connection: ACPConnection?
    private var reader: Task<Void, Never>?
    private var supervisor: Task<Void, Never>?
    private var backoff: Task<Void, Never>?
    private var closeWaiter: CheckedContinuation<Void, Never>?
    private var acceptWaiters: [String: CheckedContinuation<Void, Never>] = [:]
    /// The live history being replayed by a load, shown once it is complete.
    private var replay: Transcript?
    private var loaded = false
    private var flushing = false
    private var isOpen = false
    private var signedOut = false
    private var retryRequested = false
    private var pendingSave: Task<Void, Never>?
    private let wakeAttempts: Int
    private let saveDelay: TimeInterval
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        workspace: Workspace, agentId: String, sessionId: String?, title: String? = nil,
        wakeAttempts: Int = 45, saveDelay: TimeInterval = 0.5,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.workspace = workspace
        self.agentId = agentId
        self.sessionId = sessionId
        self.title = title
        self.wakeAttempts = wakeAttempts
        self.saveDelay = saveDelay
        self.sleep = sleep
    }

    public var isWorking: Bool { transcript.turnInFlight }
    /// Sending needs only text: the outbox holds it until the Agent is there.
    public var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func outboxItem(_ id: String) -> OutboxItem? { outbox.first { $0.id == id } }

    // MARK: Opening and closing

    /// Shows the saved messages, then connects and loads the live history.
    /// Returns after the first attempt; later ones run while it stays open.
    public func open() async {
        guard !isOpen else { return }
        isOpen = true
        restoreSaved()
        Task { [weak self] in await self?.loadModelMenu() }
        await attempt()
        supervisor = Task { [weak self] in await self?.supervise() }
    }

    public func close() {
        isOpen = false
        supervisor?.cancel()
        supervisor = nil
        backoff?.cancel()
        teardown()
        saveNow()
        phase = .idle
    }

    /// Tries to connect now instead of waiting out the delay.
    public func retryNow() {
        guard isOpen, phase != .ready else { return }
        retryRequested = true
        backoff?.cancel()
    }

    private func restoreSaved() {
        guard let sessionId, let cache = workspace.cache, transcript.isEmpty else { return }
        if let saved = cache.session(host: workspace.host, agentId: agentId, sessionId: sessionId) {
            transcript.restore(saved.messages)
            showingSaved = true
        }
        outbox = cache.outbox(host: workspace.host, agentId: agentId, sessionId: sessionId)
        showOutbox()
    }

    /// Keeps the Session connected while it is open, retrying with a delay
    /// that grows to half a minute.
    private func supervise() async {
        var delay: TimeInterval = 1
        while isOpen && !Task.isCancelled && !signedOut {
            if phase == .ready {
                await waitForClose()
                delay = 1
            }
            guard isOpen, !Task.isCancelled else { return }
            if !retryRequested {
                let wait = Task { [sleep] in _ = try? await sleep(delay) }
                backoff = wait
                await wait.value
            }
            retryRequested = false
            guard isOpen, !Task.isCancelled else { return }
            delay = min(delay * 2, 30)
            await attempt()
        }
    }

    private func waitForClose() async {
        guard connection != nil else { return }
        await withCheckedContinuation { closeWaiter = $0 }
    }

    /// One try at connecting and loading the history.
    private func attempt() async {
        let asleep = workspace.agent(agentId)?.state.isAwake == false
        phase = asleep ? .waking : .connecting
        do {
            let connection = try await connect(asleep: asleep)
            guard isOpen else {
                await connection.close()
                return
            }
            self.connection = connection
            loaded = false
            follow(connection)
            if let sessionId {
                replay = Transcript()
                _ = try await connection.loadSession(sessionId)
            } else {
                loaded = true
            }
            phase = .ready
            flush()
        } catch {
            teardown()
            signedOut = (error as? AuthError) == .signedOut
            phase = .offline(describe(error))
            // The Agent may have gone to sleep since the list was read.
            if !asleep && !signedOut { await workspace.refresh() }
        }
    }

    private func connect(asleep: Bool) async throws -> ACPConnection {
        var lastError: Error = ACPError.closed
        // A sleeping Agent is woken and retried for as long as a wake may
        // take; an awake one gets one try, and the supervisor tries again.
        if asleep { try? await workspace.api.wake(agentId: agentId) }
        for attempt in 0..<(asleep ? max(wakeAttempts, 1) : 1) {
            if attempt > 0 { try await sleep(2) }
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
            }
        }
        throw lastError
    }

    // MARK: Sending

    /// Puts the draft in the outbox and shows it at once. It is sent when
    /// the Agent is connected; in a new chat that opens the Session first.
    public func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        sendError = nil
        let item = OutboxItem(id: UUID().uuidString, text: text, createdAt: Date())
        outbox.append(item)
        transcript.addLocalPrompt(promptId: item.id, text: text)
        saveOutbox()
        scheduleSave()
        flush()
    }

    /// Sends a message that failed again, and those waiting behind it.
    public func retry(_ id: String) {
        guard let item = outboxItem(id), item.state == .failed else { return }
        update(id) {
            $0.state = .waiting
            $0.failure = nil
        }
        transcript.retryLocalPrompt(promptId: id)
        if phase == .ready { flush() } else { retryNow() }
    }

    /// Drops a message the runtime does not have.
    public func discard(_ id: String) {
        guard let item = outboxItem(id), item.state == .waiting || item.state == .failed else {
            return
        }
        outbox.removeAll { $0.id == id }
        transcript.removeLocalPrompt(promptId: id)
        saveOutbox()
        scheduleSave()
        flush()
    }

    /// Sends the waiting messages one at a time, in order, each once the
    /// runtime has accepted the one before. A failed message stops it, so
    /// nothing overtakes a message that has not gone.
    private func flush() {
        guard !flushing, loaded, let connection else { return }
        flushing = true
        Task { [weak self] in
            await self?.drain(connection)
            self?.flushing = false
        }
    }

    private func drain(_ connection: ACPConnection) async {
        while self.connection === connection,
            let item = outbox.first(where: { $0.state == .waiting || $0.state == .failed }),
            item.state == .waiting
        {
            if sessionId == nil {
                do {
                    sessionId = try await connection.newSession()
                } catch {
                    sendError = describe(error)
                    return
                }
                saveOutbox()
            }
            guard let sessionId else { return }
            update(item.id) { $0.state = .sending }
            Task { [weak self] in
                do {
                    try await connection.prompt(
                        sessionId: sessionId, text: item.text, promptId: item.id)
                    // A runtime that reports no delivery still ran it.
                    self?.transcript.confirmLocalPrompt(promptId: item.id)
                    self?.delivered(item.id)
                } catch {
                    self?.failed(item.id, error)
                }
            }
            await withCheckedContinuation { acceptWaiters[item.id] = $0 }
        }
    }

    private func update(_ id: String, _ change: (inout OutboxItem) -> Void) {
        guard let index = outbox.firstIndex(where: { $0.id == id }) else { return }
        change(&outbox[index])
        saveOutbox()
    }

    private func resumeAccept(_ id: String) {
        acceptWaiters.removeValue(forKey: id)?.resume()
    }

    private func delivered(_ id: String) {
        if outboxItem(id) != nil {
            outbox.removeAll { $0.id == id }
            saveOutbox()
        }
        resumeAccept(id)
    }

    private func failed(_ id: String, _ error: Error) {
        defer { resumeAccept(id) }
        guard let item = outboxItem(id), item.state == .sending || item.state == .queued else {
            return
        }
        // A closed connection leaves its fate to the next load.
        if (error as? ACPError) == .closed, sessionId != nil {
            update(id) { $0.state = .uncertain }
            return
        }
        let reason = describe(error)
        update(id) {
            $0.state = .failed
            $0.failure = reason
        }
        transcript.failLocalPrompt(promptId: id, reason: reason)
    }

    /// Shows each outbox message the transcript does not hold yet.
    private func showOutbox() {
        for item in outbox {
            transcript.addLocalPrompt(promptId: item.id, text: item.text)
            if item.state == .failed {
                transcript.failLocalPrompt(promptId: item.id, reason: item.failure ?? "Not sent")
            }
        }
    }

    /// After a load: a message whose fate was unknown is delivered when the
    /// history holds it under its id, and failed when it does not. It is
    /// never resent on its own (ADR-082).
    private func reconcileOutbox() {
        let logged = Set(transcript.messages.filter { $0.role == .user }.map(\.id))
        let queued = Set(transcript.queue.compactMap(\.promptId))
        for item in outbox where item.state != .waiting && item.state != .failed {
            if logged.contains(item.id) || queued.contains(item.id) {
                outbox.removeAll { $0.id == item.id }
            } else {
                update(item.id) {
                    $0.state = .failed
                    $0.failure = "The connection closed before the agent got it."
                }
            }
        }
        saveOutbox()
        showOutbox()
    }

    // MARK: Model

    private func loadModelMenu() async {
        async let catalog = workspace.api.modelCatalog(agentId: agentId)
        async let pair = workspace.api.sessionPair(agentId: agentId)
        guard let catalog = try? await catalog else { return }
        let menu = ModelMenu(catalog: catalog, pair: (try? await pair) ?? nil)
        if !menu.isEmpty { modelMenu = menu }
    }

    /// Moves the Agent's chats to a pick from the model menu: saved as its
    /// chat default, and taken up by this thread when it is open.
    public func choose(_ pair: SessionPair) async {
        guard var menu = modelMenu, pair != menu.pair else { return }
        let previous = menu.pair
        menu.pair = pair
        modelMenu = menu
        do {
            try await workspace.api.remember(pair, agentId: agentId)
        } catch {
            menu.pair = previous
            modelMenu = menu
            sendError = "Could not change the model: \(describe(error))"
            return
        }
        sendError = nil
        guard let connection, let sessionId else { return }
        do {
            if let model = pair.model, model != previous?.model {
                _ = try await connection.request(
                    "_platform/session/pin_model",
                    ["sessionId": .string(sessionId), "model": .string(model), "follows": .null])
            }
            let changed = (pair.settings ?? [:]).filter { previous?.settings?[$0.key] != $0.value }
            if !changed.isEmpty {
                _ = try await connection.request(
                    "_platform/session/configure",
                    [
                        "sessionId": .string(sessionId),
                        "settings": .object(changed.mapValues { .string($0) }), "follows": .null,
                    ])
            }
        } catch {
            sendError = "New threads will use it. This thread could not switch: \(describe(error))"
        }
    }

    // MARK: Turn controls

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

    // MARK: Events

    private func follow(_ connection: ACPConnection) {
        reader = Task { [weak self] in
            for await event in connection.events {
                guard let self else { return }
                self.handle(event, from: connection)
            }
        }
    }

    private func handle(_ event: ACPEvent, from source: ACPConnection) {
        guard source === connection else { return }
        switch event {
        case .sessionUpdate(let id, let update, let meta):
            guard id == sessionId else { return }
            if replay != nil {
                replay?.apply(update: update, meta: meta)
            } else {
                transcript.apply(update: update, meta: meta)
                scheduleSave()
            }
        case .platform(let method, let params):
            guard params["sessionId"]?.stringValue == sessionId else { return }
            if let promptId = params["promptId"]?.stringValue, outboxItem(promptId) != nil {
                if method == "platform/promptAccepted" {
                    if params["queued"]?.boolValue == true {
                        update(promptId) { $0.state = .queued }
                        resumeAccept(promptId)
                    } else {
                        delivered(promptId)
                    }
                } else if method == "platform/promptStarted" {
                    delivered(promptId)
                }
            }
            if replay != nil {
                replay?.apply(platform: method, params: params)
            } else {
                transcript.apply(platform: method, params: params)
                scheduleSave()
            }
        case .sessionLoaded(let id, let result):
            guard id == sessionId, var fresh = replay else { return }
            fresh.finishLoad(result)
            transcript = fresh
            replay = nil
            showingSaved = false
            loaded = true
            reconcileOutbox()
            saveNow()
            flush()
        case .permissionRequest(let request):
            guard request.sessionId == sessionId else { return }
            permissions.append(request)
        case .closed:
            dropConnection()
            if isOpen { phase = .offline("The connection to the agent closed.") }
        }
    }

    /// Forgets the connection. What was sent but not settled becomes
    /// uncertain, for the next load to decide.
    private func dropConnection() {
        reader?.cancel()
        reader = nil
        connection = nil
        replay = nil
        loaded = false
        for item in outbox where item.state == .sending || item.state == .queued {
            if sessionId == nil {
                update(item.id) {
                    $0.state = .failed
                    $0.failure = "Not sent"
                }
                transcript.failLocalPrompt(promptId: item.id, reason: "Not sent")
            } else {
                update(item.id) { $0.state = .uncertain }
            }
        }
        for id in Array(acceptWaiters.keys) { resumeAccept(id) }
        closeWaiter?.resume()
        closeWaiter = nil
    }

    private func teardown() {
        let closing = connection
        dropConnection()
        Task { await closing?.close() }
    }

    // MARK: Saving

    private func saveOutbox() {
        guard let sessionId, let cache = workspace.cache else { return }
        cache.saveOutbox(outbox, host: workspace.host, agentId: agentId, sessionId: sessionId)
    }

    /// Saves the transcript a moment after it changes, so a streaming reply
    /// is written a few times a second at most.
    private func scheduleSave() {
        guard pendingSave == nil, workspace.cache != nil else { return }
        if saveDelay <= 0 { return saveNow() }
        pendingSave = Task { [weak self, saveDelay] in
            try? await Task.sleep(nanoseconds: UInt64(saveDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        guard let sessionId, let cache = workspace.cache, !transcript.isEmpty else { return }
        cache.saveSession(
            SavedSession(
                agentId: agentId, sessionId: sessionId, title: title, savedAt: Date(),
                messages: transcript.tail(LocalCache.messagesPerSession)),
            host: workspace.host)
    }
}
