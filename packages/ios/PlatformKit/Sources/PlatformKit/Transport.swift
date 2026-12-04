import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One HTTP exchange. A protocol so tests answer requests from memory.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionHTTPTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let http = response as? HTTPURLResponse {
                    continuation.resume(returning: (data ?? Data(), http))
                } else {
                    continuation.resume(throwing: URLError(.badServerResponse))
                }
            }
            task.resume()
        }
    }
}

/// An open text WebSocket. `receive` throws once the socket is closed.
public protocol WebSocketChannel: Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close()
}

public protocol WebSocketConnector: Sendable {
    func connect(_ url: URL) async throws -> WebSocketChannel
}

public struct URLSessionWebSocketConnector: WebSocketConnector {
    private let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public func connect(_ url: URL) async throws -> WebSocketChannel {
        let task = session.webSocketTask(with: url)
        task.resume()
        return URLSessionWebSocketChannel(task: task)
    }
}

final class URLSessionWebSocketChannel: WebSocketChannel, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) { self.task = task }

    func send(_ text: String) async throws {
        try await task.send(.string(text))
    }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: return ""
        }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
    }
}

/// The addresses of one install, derived from the address a person types.
public struct PlatformHost: Equatable, Hashable, Codable, Sendable {
    public let baseURL: URL

    public init?(_ text: String) {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if !trimmed.contains("://") { trimmed = "https://" + trimmed }
        guard let url = URL(string: trimmed), let scheme = url.scheme,
            scheme == "https" || scheme == "http", url.host != nil
        else { return nil }
        self.baseURL = url
    }

    public func http(_ path: String) -> URL {
        URL(string: baseURL.absoluteString + path)!
    }

    public func webSocket(_ path: String, query: [(String, String)] = []) -> URL {
        var text = baseURL.absoluteString
        if text.hasPrefix("https://") {
            text = "wss://" + text.dropFirst("https://".count)
        } else if text.hasPrefix("http://") {
            text = "ws://" + text.dropFirst("http://".count)
        }
        text += path
        if !query.isEmpty {
            text += "?" + query.map { "\($0.0)=\(percentEncode($0.1))" }.joined(separator: "&")
        }
        return URL(string: text)!
    }
}

private let unreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

/// Percent-encodes everything outside the RFC 3986 unreserved set, so a `+`
/// or `&` inside a JSON input survives the server's query parser.
func percentEncode(_ text: String) -> String {
    text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
}

func formBody(_ fields: [(String, String)]) -> Data {
    Data(fields.map { "\($0.0)=\(percentEncode($0.1))" }.joined(separator: "&").utf8)
}

public enum PlatformDate {
    /// Parses the ISO 8601 instants the api-server sends, with or without
    /// fractional seconds.
    public static func parse(_ text: String?) -> Date? {
        guard let text else { return nil }
        // Lists sort and group by these dates on every draw, so each text is
        // parsed once: building a formatter costs far more than a lookup.
        if let known = parsed.object(forKey: text as NSString) { return known as Date }
        guard let date = fractional.date(from: text) ?? plain.date(from: text) else { return nil }
        parsed.setObject(date as NSDate, forKey: text as NSString)
        return date
    }

    // Both types are documented as safe to use from several threads.
    private static let parsed: NSCache<NSString, NSDate> = {
        let cache = NSCache<NSString, NSDate>()
        cache.countLimit = 4096
        return cache
    }()
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}
