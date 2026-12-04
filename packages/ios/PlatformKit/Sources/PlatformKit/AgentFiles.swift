import Foundation

/// One name in a directory of an Agent's home.
public struct DirEntry: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let name: String
    public let type: String

    public var id: String { name }
    public var isDirectory: Bool { type == "dir" }

    public init(name: String, type: String) {
        self.name = name
        self.type = type
    }
}

/// A directory's listing, or why it could not be read.
public struct DirListing: Codable, Equatable, Sendable {
    public let path: String
    public let ok: Bool
    public let entries: [DirEntry]?
    public let error: String?

    /// Folders first, each run by name, as a file browser lists them.
    public var sorted: [DirEntry] {
        (entries ?? []).sorted {
            $0.isDirectory != $1.isDirectory
                ? $0.isDirectory
                : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

struct DirListings: Codable, Sendable {
    let results: [DirListing]
}

/// A file read from an Agent's home.
public struct AgentFile: Codable, Equatable, Sendable {
    public let path: String
    public let content: String
    public let binary: Bool
    public let mimeType: String?
    /// When the file last changed, which a save sends back so that it never
    /// overwrites a change made since the file was read.
    public var mtimeMs: Double?

    public init(
        path: String, content: String, binary: Bool = false, mimeType: String? = nil,
        mtimeMs: Double? = nil
    ) {
        self.path = path
        self.content = content
        self.binary = binary
        self.mimeType = mimeType
        self.mtimeMs = mtimeMs
    }

    public var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    public var isMarkdown: Bool {
        let lower = path.lowercased()
        return lower.hasSuffix(".md") || lower.hasSuffix(".markdown") || mimeType == "text/markdown"
    }
}

/// How full an Agent's home is.
public struct HomeVolume: Codable, Equatable, Sendable {
    public let freeBytes: Double
    public let totalBytes: Double
    public let full: Bool

    public var usedBytes: Double { max(0, totalBytes - freeBytes) }
}

/// Something an Agent made and kept in the library.
public struct LibraryArtifact: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let kind: String
    public let fileName: String
    public let sizeBytes: Double?
    public let agentId: String?
    public let updatedAt: String?
    /// The link anyone it is shared with can open; nil while it is private.
    public let shareUrl: String?

    /// Where a browser shows the artifact: its share page, else its own page
    /// in the web app, which asks the owner to sign in.
    public func webURL(host: PlatformHost) -> URL {
        if let shareUrl, let url = URL(string: shareUrl), url.scheme?.hasPrefix("http") == true {
            return url
        }
        let escaped = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return host.http("/artifacts/\(escaped)/view")
    }
}

struct FileWritten: Codable, Sendable {
    let mtimeMs: Double
}

public struct ArtifactContent: Codable, Equatable, Sendable {
    public let kind: String
    public let fileName: String
    public let content: String
    public let binary: Bool
    public let tooLarge: Bool
}
