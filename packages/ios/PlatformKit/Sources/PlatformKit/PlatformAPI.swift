import Foundation

/// The api-server procedures the app calls, typed.
public struct PlatformAPI: Sendable {
    public let trpc: TRPCClient
    private let host: PlatformHost
    private let http: HTTPTransport
    private let token: TokenSource

    public init(host: PlatformHost, http: HTTPTransport, token: @escaping TokenSource) {
        self.host = host
        self.http = http
        self.token = token
        trpc = TRPCClient(baseURL: host.http("/api/trpc"), http: http, token: token)
    }

    /// One Agent's own runtime, which answers only while the Agent is up.
    private func runtime(_ agentId: String) -> TRPCClient {
        let id = agentId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? agentId
        return TRPCClient(baseURL: host.http("/api/agents/\(id)/trpc"), http: http, token: token)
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

    /// Denies approvals without a rule, as the browser's "Deny all" does.
    public func dismissApprovals(ids: [String]) async throws {
        // The server takes at most 500 at a time.
        for start in stride(from: 0, to: ids.count, by: 200) {
            let batch = ids[start..<min(start + 200, ids.count)]
            try await trpc.mutation(
                "approvals.dismissMany", input: ["ids": .array(batch.map { .string($0) })],
                as: JSONValue.self)
        }
    }

    public func rename(agentId: String, to name: String) async throws {
        try await trpc.mutation(
            "agents.update", input: ["id": .string(agentId), "name": .string(name)],
            as: JSONValue.self)
    }

    /// Gives an Agent the character its avatar is drawn as, as the web does.
    public func setAvatar(agentId: String, to character: AvatarCharacter) async throws {
        try await trpc.mutation(
            "agents.update", input: ["id": .string(agentId), "avatar": .string(character.rawValue)],
            as: JSONValue.self)
    }

    /// The characters the owner unlocked on the Get started checklist, which
    /// are the ones the web offers for an Agent.
    public func unlockedAvatars() async throws -> [AvatarCharacter] {
        struct Progress: Decodable {
            struct Unlock: Decodable { let character: String }
            let unlocks: [Unlock]
        }
        let progress: Progress = try await trpc.query("gettingStarted.progress")
        return progress.unlocks.compactMap { AvatarCharacter(rawValue: $0.character) }
    }

    // MARK: An Agent's files and artifacts

    /// One directory of the Agent's home; "" is the home itself.
    public func directory(agentId: String, path: String) async throws -> DirListing {
        let listings: DirListings = try await runtime(agentId).query(
            "files.listDirs", input: ["paths": [.string(path)]])
        guard let listing = listings.results.first(where: { $0.path == path }) else {
            throw TRPCError(code: "NOT_FOUND", httpStatus: 404, message: "No such folder")
        }
        return listing
    }

    public func file(agentId: String, path: String) async throws -> AgentFile {
        try await runtime(agentId).query("files.read", input: ["path": .string(path)])
    }

    /// Saves a file, refused if it changed since `expectedMtimeMs`. Returns
    /// the file's new modification time.
    public func write(
        agentId: String, path: String, content: String, expectedMtimeMs: Double?
    ) async throws -> Double {
        var input: [String: JSONValue] = ["path": .string(path), "content": .string(content)]
        if let expectedMtimeMs { input["expectedMtimeMs"] = .double(expectedMtimeMs) }
        let written: FileWritten = try await runtime(agentId).mutation(
            "files.write", input: .object(input))
        return written.mtimeMs
    }

    public func volume(agentId: String) async throws -> HomeVolume? {
        try await runtime(agentId).query("files.volume", as: HomeVolume?.self)
    }

    public func artifacts(agentId: String) async throws -> [LibraryArtifact] {
        try await trpc.query("artifactLibrary.list", input: ["agentId": .string(agentId)])
    }

    public func artifactContent(id: String) async throws -> ArtifactContent {
        try await trpc.query("artifactLibrary.getContent", input: ["id": .string(id)])
    }
}
