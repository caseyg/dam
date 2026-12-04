import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A refusal from a tRPC procedure, with the server's own reason.
public struct TRPCError: Error, Equatable, Sendable {
    /// The tRPC code, such as `UNAUTHORIZED`, `FORBIDDEN` or `NOT_FOUND`.
    public let code: String?
    public let httpStatus: Int
    public let message: String

    public var isUnauthorized: Bool { code == "UNAUTHORIZED" || httpStatus == 401 }
}

public typealias TokenSource = @Sendable () async throws -> String

/// Calls tRPC procedures over plain HTTP, one request per call, as the CLI
/// does. The api-server uses no data transformer, so inputs and results are
/// plain JSON.
public struct TRPCClient: Sendable {
    private let baseURL: URL
    private let http: HTTPTransport
    private let token: TokenSource

    /// `baseURL` is the router's root: `/api/trpc` for the api-server, or
    /// `/api/agents/<id>/trpc` for one Agent's runtime.
    public init(baseURL: URL, http: HTTPTransport, token: @escaping TokenSource) {
        self.baseURL = baseURL
        self.http = http
        self.token = token
    }

    public func query<Output: Decodable>(
        _ path: String, input: JSONValue? = nil, as type: Output.Type = Output.self
    ) async throws -> Output {
        var text = baseURL.absoluteString + "/" + path
        if let input { text += "?input=" + percentEncode(input.jsonString()) }
        var request = URLRequest(url: URL(string: text)!)
        request.httpMethod = "GET"
        return try await run(request)
    }

    @discardableResult
    public func mutation<Output: Decodable>(
        _ path: String, input: JSONValue? = nil, as type: Output.Type = Output.self
    ) async throws -> Output {
        var request = URLRequest(url: URL(string: baseURL.absoluteString + "/" + path)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let input { request.httpBody = Data(input.jsonString().utf8) }
        return try await run(request)
    }

    private func run<Output: Decodable>(_ request: URLRequest) async throws -> Output {
        var request = request
        request.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await http.send(request)
        let envelope = try? JSONDecoder().decode(JSONValue.self, from: data)
        if let error = envelope?["error"] {
            throw TRPCError(
                code: error.at("data", "code")?.stringValue,
                httpStatus: error.at("data", "httpStatus")?.intValue ?? response.statusCode,
                message: error["message"]?.stringValue ?? "request failed"
            )
        }
        guard (200..<300).contains(response.statusCode), let envelope else {
            throw TRPCError(
                code: nil, httpStatus: response.statusCode,
                message: "the server answered \(response.statusCode)")
        }
        // A procedure that returns nothing sends no `data` key at all.
        let payload = envelope.at("result", "data") ?? .null
        return try payload.decode(Output.self)
    }
}

/// The result of a procedure that returns nothing.
public struct Empty: Decodable, Sendable {
    public init() {}
    public init(from decoder: Decoder) throws {}
}
