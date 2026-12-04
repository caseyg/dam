import Foundation

/// What an Agent's chat runs on: the harness, the provider Connection, the
/// model, and the harness's own settings such as thinking.
public struct SessionPair: Codable, Equatable, Sendable {
    public var harness: String
    public var provider: String?
    public var model: String?
    public var settings: [String: String]?

    public init(harness: String, provider: String?, model: String?, settings: [String: String]? = nil) {
        self.harness = harness
        self.provider = provider
        self.model = model
        self.settings = settings
    }

    /// As the server takes it: `provider` and `model` are always sent, null
    /// when unset.
    var json: [String: JSONValue] {
        var object: [String: JSONValue] = [
            "harness": .string(harness),
            "provider": provider.map { .string($0) } ?? .null,
            "model": model.map { .string($0) } ?? .null,
        ]
        if let settings, !settings.isEmpty {
            object["settings"] = .object(settings.mapValues { .string($0) })
        }
        return object
    }
}

/// The models an Agent can run on, by provider, and the settings each
/// harness offers per session.
public struct ModelCatalog: Decodable, Equatable, Sendable {
    public struct Model: Decodable, Equatable, Sendable, Identifiable {
        /// The name a session stores, qualified by its provider's alias.
        public let name: String
        public let upstreamId: String
        public let harnesses: [String]

        public var id: String { name }
    }

    public struct Provider: Decodable, Equatable, Sendable, Identifiable {
        public let connectionId: String
        public let displayName: String
        public let status: String
        public let harnesses: [String]
        public let models: [Model]

        public var id: String { connectionId }
    }

    public struct Choice: Decodable, Equatable, Sendable {
        public let value: String
        public let name: String
    }

    public struct Option: Decodable, Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public let category: String
        public let `default`: String?
        public let choices: [Choice]
        public let subagents: Bool?
    }

    public struct Harness: Decodable, Equatable, Sendable {
        public struct Config: Decodable, Equatable, Sendable {
            public let options: [Option]
        }

        public let name: String
        public let harnessConfigCatalog: Config?
        public let sessionSettings: [String]?
    }

    public let defaultHarness: String
    public let harnesses: [Harness]
    public let providers: [Provider]
}

extension PlatformAPI {
    /// What the Agent's next chat starts on, when the owner picked something.
    public func sessionPair(agentId: String) async throws -> SessionPair? {
        let value: JSONValue = try await trpc.query(
            "harnessConfig.sessionPair", input: ["agentId": .string(agentId)])
        return value == .null ? nil : try value.decode(SessionPair.self)
    }

    public func modelCatalog(agentId: String) async throws -> ModelCatalog {
        try await trpc.query("connections.agentCatalog", input: ["agentId": .string(agentId)])
    }

    /// Saves the pick as the Agent's chat default, as the web does.
    public func remember(_ pair: SessionPair, agentId: String) async throws {
        var input = pair.json
        input["agentId"] = .string(agentId)
        input["kind"] = "chat"
        try await trpc.mutation("harnessConfig.rememberSessionPair", input: .object(input), as: JSONValue.self)
    }
}
