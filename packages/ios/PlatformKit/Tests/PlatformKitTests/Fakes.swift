import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import PlatformKit

/// Answers HTTP requests from a closure and remembers what was asked.
final class FakeHTTP: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let handler: @Sendable (URLRequest, Int) -> (Int, String)

    init(_ handler: @escaping @Sendable (URLRequest, Int) -> (Int, String)) {
        self.handler = handler
    }

    var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        let index = recorded.count
        recorded.append(request)
        lock.unlock()
        let (status, body) = handler(request, index)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }
}

/// A WebSocket whose server side the test drives.
final class FakeSocket: WebSocketChannel, WebSocketConnector, @unchecked Sendable {
    private let lock = NSLock()
    private var sentFrames: [String] = []
    private var inbox: [String] = []
    private var waiter: CheckedContinuation<String, Error>?
    private var closed = false
    private(set) var connectedURL: URL?
    /// Called with each frame the client sends, to script the server.
    var onSend: (@Sendable (FakeSocket, JSONValue?, String) -> Void)?

    var sent: [String] {
        lock.lock(); defer { lock.unlock() }
        return sentFrames
    }

    var sentJSON: [JSONValue] { sent.compactMap(JSONValue.parse) }

    func connect(_ url: URL) async throws -> WebSocketChannel {
        connectedURL = url
        return self
    }

    func send(_ text: String) async throws {
        lock.lock()
        if closed {
            lock.unlock()
            throw URLError(.networkConnectionLost)
        }
        sentFrames.append(text)
        let onSend = self.onSend
        lock.unlock()
        onSend?(self, JSONValue.parse(text), text)
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if !inbox.isEmpty {
                let next = inbox.removeFirst()
                lock.unlock()
                continuation.resume(returning: next)
            } else if closed {
                lock.unlock()
                continuation.resume(throwing: URLError(.networkConnectionLost))
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    /// Delivers a frame from the server.
    func push(_ text: String) {
        lock.lock()
        if let waiter {
            self.waiter = nil
            lock.unlock()
            waiter.resume(returning: text)
        } else {
            inbox.append(text)
            lock.unlock()
        }
    }

    func push(_ value: JSONValue) { push(value.jsonString()) }

    func close() {
        lock.lock()
        closed = true
        let waiter = self.waiter
        self.waiter = nil
        lock.unlock()
        waiter?.resume(throwing: URLError(.networkConnectionLost))
    }
}

func queryInput(_ request: URLRequest) -> JSONValue? {
    guard let query = request.url?.query, query.hasPrefix("input=") else { return nil }
    return String(query.dropFirst("input=".count)).removingPercentEncoding
        .flatMap(JSONValue.parse)
}

let testHost = PlatformHost("https://dam.example.com")!
