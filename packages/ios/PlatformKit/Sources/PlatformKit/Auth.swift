import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What `/api/auth/config` says about an install's Keycloak realm.
public struct AuthConfig: Codable, Equatable, Sendable {
    public let issuer: String
    public let clientId: String
    public let cliClientId: String
}

public struct OIDCEndpoints: Codable, Equatable, Sendable {
    public let tokenEndpoint: URL
    public let deviceAuthorizationEndpoint: URL
    public let revocationEndpoint: URL?
}

/// A started device sign-in: the address the person opens to approve it.
public struct DeviceAuthorization: Equatable, Sendable {
    public let deviceCode: String
    public let userCode: String
    public let verificationURI: URL
    public let verificationURIComplete: URL?
    public let expiresIn: TimeInterval
    public let interval: TimeInterval

    /// The address to open: the one that already carries the code when the
    /// realm gives it.
    public var approvalURL: URL { verificationURIComplete ?? verificationURI }
}

public struct TokenSet: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date

    public init(accessToken: String, refreshToken: String?, expiresAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }
}

public enum AuthError: Error, Equatable {
    case configUnavailable(Int)
    case deviceFlowUnsupported
    case denied
    case expired
    case signedOut
    case server(String)
}

/// Signs a person in to an install with the OAuth device flow, the flow the
/// `dam` CLI uses, on the CLI's public Keycloak client. It needs no redirect
/// address registered for the app, so it works against any install as is.
public struct AuthClient: Sendable {
    public static let scope = "openid profile email offline_access"

    private let host: PlatformHost
    private let http: HTTPTransport

    public init(host: PlatformHost, http: HTTPTransport = URLSessionHTTPTransport()) {
        self.host = host
        self.http = http
    }

    public func fetchConfig() async throws -> AuthConfig {
        let (data, response) = try await http.send(URLRequest(url: host.http("/api/auth/config")))
        guard response.statusCode == 200 else {
            throw AuthError.configUnavailable(response.statusCode)
        }
        return try JSONDecoder().decode(AuthConfig.self, from: data)
    }

    public func discover(issuer: String) async throws -> OIDCEndpoints {
        var base = issuer
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/.well-known/openid-configuration") else {
            throw AuthError.server("issuer is not an address")
        }
        let (data, _) = try await http.send(URLRequest(url: url))
        let doc = try JSONDecoder().decode(JSONValue.self, from: data)
        guard let token = doc["token_endpoint"]?.stringValue.flatMap(URL.init(string:)) else {
            throw AuthError.server("issuer names no token endpoint")
        }
        guard
            let device = doc["device_authorization_endpoint"]?.stringValue
                .flatMap(URL.init(string:))
        else { throw AuthError.deviceFlowUnsupported }
        return OIDCEndpoints(
            tokenEndpoint: token,
            deviceAuthorizationEndpoint: device,
            revocationEndpoint: doc["revocation_endpoint"]?.stringValue.flatMap(URL.init(string:))
        )
    }

    public func startDeviceFlow(
        endpoints: OIDCEndpoints, clientId: String
    ) async throws -> DeviceAuthorization {
        let doc = try await postForm(
            endpoints.deviceAuthorizationEndpoint,
            [("client_id", clientId), ("scope", Self.scope)]
        ).json
        guard let deviceCode = doc["device_code"]?.stringValue,
            let userCode = doc["user_code"]?.stringValue,
            let verification = doc["verification_uri"]?.stringValue.flatMap(URL.init(string:))
        else { throw AuthError.server(errorText(doc) ?? "device sign-in was refused") }
        return DeviceAuthorization(
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURI: verification,
            verificationURIComplete: doc["verification_uri_complete"]?.stringValue
                .flatMap(URL.init(string:)),
            expiresIn: TimeInterval(doc["expires_in"]?.intValue ?? 600),
            interval: TimeInterval(doc["interval"]?.intValue ?? 5)
        )
    }

    /// Asks the token endpoint until the person approves, refuses, or the
    /// code lapses. `sleep` is a parameter so tests do not wait.
    public func pollForToken(
        endpoints: OIDCEndpoints,
        clientId: String,
        authorization: DeviceAuthorization,
        now: @Sendable () -> Date = { Date() },
        sleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) async throws -> TokenSet {
        var interval = authorization.interval
        let deadline = now().addingTimeInterval(authorization.expiresIn)
        while now() < deadline {
            try await sleep(interval)
            let doc = try await postForm(
                endpoints.tokenEndpoint,
                [
                    ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
                    ("client_id", clientId),
                    ("device_code", authorization.deviceCode),
                ]
            ).json
            if let tokens = tokenSet(doc, now: now()) { return tokens }
            switch doc["error"]?.stringValue {
            case "authorization_pending": continue
            case "slow_down": interval += 5
            case "access_denied": throw AuthError.denied
            case "expired_token": throw AuthError.expired
            default: throw AuthError.server(errorText(doc) ?? "sign-in failed")
            }
        }
        throw AuthError.expired
    }

    public func refresh(
        endpoints: OIDCEndpoints, clientId: String, refreshToken: String,
        now: Date = Date()
    ) async throws -> TokenSet {
        let doc = try await postForm(
            endpoints.tokenEndpoint,
            [
                ("grant_type", "refresh_token"),
                ("client_id", clientId),
                ("refresh_token", refreshToken),
            ]
        ).json
        guard var tokens = tokenSet(doc, now: now) else {
            if doc["error"]?.stringValue == "invalid_grant" { throw AuthError.signedOut }
            throw AuthError.server(errorText(doc) ?? "refresh failed")
        }
        // Keycloak may leave the refresh token out when it did not rotate it.
        if tokens.refreshToken == nil { tokens.refreshToken = refreshToken }
        return tokens
    }

    public func revoke(
        endpoints: OIDCEndpoints, clientId: String, refreshToken: String
    ) async {
        guard let url = endpoints.revocationEndpoint else { return }
        _ = try? await postForm(
            url,
            [
                ("client_id", clientId),
                ("token", refreshToken),
                ("token_type_hint", "refresh_token"),
            ])
    }

    private func postForm(
        _ url: URL, _ fields: [(String, String)]
    ) async throws -> (json: JSONValue, status: Int) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = formBody(fields)
        let (data, response) = try await http.send(request)
        let json = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        return (json, response.statusCode)
    }

    private func tokenSet(_ doc: JSONValue, now: Date) -> TokenSet? {
        guard let access = doc["access_token"]?.stringValue else { return nil }
        return TokenSet(
            accessToken: access,
            refreshToken: doc["refresh_token"]?.stringValue,
            expiresAt: now.addingTimeInterval(TimeInterval(doc["expires_in"]?.intValue ?? 60))
        )
    }

    private func errorText(_ doc: JSONValue) -> String? {
        doc["error_description"]?.stringValue ?? doc["error"]?.stringValue
    }
}

/// Where a signed-in install's tokens are kept between launches.
public protocol TokenStore: Sendable {
    func load(host: PlatformHost) -> TokenSet?
    func save(_ tokens: TokenSet, host: PlatformHost)
    func clear(host: PlatformHost)
}

public final class InMemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [PlatformHost: TokenSet] = [:]

    public init() {}

    public func load(host: PlatformHost) -> TokenSet? {
        lock.lock(); defer { lock.unlock() }
        return tokens[host]
    }

    public func save(_ tokens: TokenSet, host: PlatformHost) {
        lock.lock(); defer { lock.unlock() }
        self.tokens[host] = tokens
    }

    public func clear(host: PlatformHost) {
        lock.lock(); defer { lock.unlock() }
        tokens[host] = nil
    }
}

/// Hands out a valid access token for one install, refreshing it shortly
/// before it lapses. Concurrent callers share one refresh.
public actor Credentials {
    public static let renewBeforeExpiry: TimeInterval = 45

    private let host: PlatformHost
    private let auth: AuthClient
    private let store: TokenStore
    private let endpoints: OIDCEndpoints
    private let clientId: String
    private var tokens: TokenSet
    private var renewal: Task<TokenSet, Error>?

    public init(
        host: PlatformHost, auth: AuthClient, store: TokenStore, endpoints: OIDCEndpoints,
        clientId: String, tokens: TokenSet
    ) {
        self.host = host
        self.auth = auth
        self.store = store
        self.endpoints = endpoints
        self.clientId = clientId
        self.tokens = tokens
    }

    public func accessToken(now: Date = Date()) async throws -> String {
        if tokens.expiresAt.timeIntervalSince(now) > Self.renewBeforeExpiry {
            return tokens.accessToken
        }
        if let renewal { return try await renewal.value.accessToken }
        guard let refreshToken = tokens.refreshToken else { throw AuthError.signedOut }
        let task = Task { [auth, endpoints, clientId] in
            try await auth.refresh(
                endpoints: endpoints, clientId: clientId, refreshToken: refreshToken, now: now)
        }
        renewal = task
        defer { renewal = nil }
        do {
            let fresh = try await task.value
            tokens = fresh
            store.save(fresh, host: host)
            return fresh.accessToken
        } catch AuthError.signedOut {
            store.clear(host: host)
            throw AuthError.signedOut
        }
    }

    /// Forgets the sign-in on this device at once, then tells the server.
    /// The server may be slow or out of reach, and signing out must not
    /// wait for it.
    public func signOut() async {
        store.clear(host: host)
        if let refreshToken = tokens.refreshToken {
            await auth.revoke(endpoints: endpoints, clientId: clientId, refreshToken: refreshToken)
        }
    }
}
