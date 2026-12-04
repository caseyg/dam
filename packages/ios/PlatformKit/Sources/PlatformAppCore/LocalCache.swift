import Foundation
import PlatformKit

/// A message typed in a Session but not yet in the runtime's hands, kept on
/// disk so it survives the app closing.
public struct OutboxItem: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Never sent: it goes as soon as the Agent is connected.
        case waiting
        /// Sent, waiting for the runtime to accept it.
        case sending
        /// Accepted but parked behind a running turn.
        case queued
        /// The connection closed after it was sent: the next load of the
        /// history tells whether the runtime got it.
        case uncertain
        /// Not sent. It waits for the person to retry or delete it, never
        /// resent on its own (ADR-082).
        case failed
    }

    /// The prompt's id: the runtime logs the prompt under it.
    public let id: String
    public let text: String
    public let createdAt: Date
    public var state: State
    public var failure: String?

    public init(id: String, text: String, createdAt: Date, state: State = .waiting) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.state = state
    }
}

/// The newest part of a Session as last seen, shown at once on opening it.
public struct SavedSession: Codable, Equatable, Sendable {
    public var agentId: String
    public var sessionId: String
    public var title: String?
    public var savedAt: Date
    public var messages: [TranscriptMessage]
}

/// The home list as last loaded, shown at launch before the network answers.
public struct SavedHome: Codable, Equatable, Sendable {
    public var agents: [Agent]
    public var attention: AttentionList
    public var approvals: [Approval]
    public var pins: [SessionPin]
    public var savedAt: Date
}

/// What signing in learned about an install, so a restart needs no network.
public struct SavedAuth: Codable, Equatable, Sendable {
    public var endpoints: OIDCEndpoints
    public var clientId: String
}

/// Keeps the app's view of each install on disk, one folder per install:
/// the home list, the newest messages of recent Sessions, and the outboxes.
/// Saved Sessions are bounded and the oldest are dropped; outboxes are never
/// dropped, since they hold what the person wrote.
public final class LocalCache: @unchecked Sendable {
    public static let messagesPerSession = 50

    private let root: URL
    private let maxSessions: Int
    private let lock = NSLock()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public init(root: URL, maxSessions: Int = 40) {
        self.root = root
        self.maxSessions = maxSessions
    }

    /// Application Support, which the system does not purge, because the
    /// outboxes hold unsent writing.
    public static func standard() -> LocalCache {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return LocalCache(root: base.appendingPathComponent("PlatformCache", isDirectory: true))
    }

    // MARK: Home and sign-in

    public func home(host: PlatformHost) -> SavedHome? {
        read(SavedHome.self, at: file(host, "home.json"))
    }

    public func saveHome(_ home: SavedHome, host: PlatformHost) {
        write(home, to: file(host, "home.json"))
    }

    public func auth(host: PlatformHost) -> SavedAuth? {
        read(SavedAuth.self, at: file(host, "auth.json"))
    }

    public func saveAuth(_ auth: SavedAuth, host: PlatformHost) {
        write(auth, to: file(host, "auth.json"))
    }

    // MARK: Sessions

    public func session(host: PlatformHost, agentId: String, sessionId: String) -> SavedSession? {
        read(SavedSession.self, at: file(host, "sessions", key(agentId, sessionId)))
    }

    public func saveSession(_ session: SavedSession, host: PlatformHost) {
        var session = session
        session.messages = Array(session.messages.suffix(Self.messagesPerSession))
        write(session, to: file(host, "sessions", key(session.agentId, session.sessionId)))
        evictSessions(host: host)
    }

    public func outbox(host: PlatformHost, agentId: String, sessionId: String) -> [OutboxItem] {
        read([OutboxItem].self, at: file(host, "outbox", key(agentId, sessionId))) ?? []
    }

    /// Writes a Session's outbox; an empty one removes the file.
    public func saveOutbox(
        _ items: [OutboxItem], host: PlatformHost, agentId: String, sessionId: String
    ) {
        let url = file(host, "outbox", key(agentId, sessionId))
        if items.isEmpty {
            lock.lock(); defer { lock.unlock() }
            try? FileManager.default.removeItem(at: url)
        } else {
            write(items, to: url)
        }
    }

    /// Forgets everything kept for an install, as signing out does.
    public func clear(host: PlatformHost) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: folder(host))
    }

    // MARK: Files

    private func folder(_ host: PlatformHost) -> URL {
        root.appendingPathComponent(safe(host.baseURL.absoluteString), isDirectory: true)
    }

    private func file(_ host: PlatformHost, _ parts: String...) -> URL {
        parts.reduce(folder(host)) { $0.appendingPathComponent($1) }
    }

    private func key(_ agentId: String, _ sessionId: String) -> String {
        safe(agentId) + "--" + safe(sessionId) + ".json"
    }

    private func safe(_ text: String) -> String {
        String(text.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" ? Character($0) : "_"
        })
    }

    private func read<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func evictSessions(host: PlatformHost) {
        lock.lock(); defer { lock.unlock() }
        let dir = file(host, "sessions")
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard
            let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: keys),
            files.count > maxSessions
        else { return }
        let dated = files.map { url in
            (url, (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast)
        }
        for (url, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(maxSessions) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
