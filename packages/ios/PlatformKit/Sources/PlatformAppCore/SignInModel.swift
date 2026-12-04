import Foundation
import Observation
import PlatformKit

/// Signing in to an install, and remembering it between launches.
@MainActor
@Observable
public final class SignInModel {
    public enum Phase {
        case restoring
        case signedOut
        case contacting
        /// Waiting for the person to approve the sign-in in a browser.
        case approving(DeviceAuthorization)
        case signedIn(Workspace)
    }

    public private(set) var phase: Phase = .restoring
    public private(set) var error: String?
    public var hostText: String

    private let http: HTTPTransport
    private let connector: WebSocketConnector
    private let store: TokenStore
    private let remembered: RememberedHost
    private let cache: LocalCache?
    private var credentials: Credentials?
    private var attempt: Task<Void, Never>?

    public init(
        http: HTTPTransport = URLSessionHTTPTransport(),
        connector: WebSocketConnector = URLSessionWebSocketConnector(),
        store: TokenStore,
        remembered: RememberedHost = RememberedHost(),
        cache: LocalCache? = nil
    ) {
        self.http = http
        self.connector = connector
        self.store = store
        self.remembered = remembered
        self.cache = cache
        hostText = remembered.value ?? ""
    }

    /// Picks up the last install's sign-in, if its tokens are still kept.
    public func restore() async {
        if remembered.demo {
            enterDemo()
            return
        }
        guard let host = remembered.value.flatMap(PlatformHost.init),
            let tokens = store.load(host: host)
        else {
            phase = .signedOut
            return
        }
        do {
            try await enter(host: host, tokens: tokens)
        } catch {
            phase = .signedOut
            self.error = describe(error)
        }
    }

    public func signIn() {
        guard let host = PlatformHost(hostText) else {
            error = "Enter the address of your install."
            return
        }
        error = nil
        phase = .contacting
        attempt?.cancel()
        attempt = Task {
            do {
                let auth = AuthClient(host: host, http: http)
                // An install that does not answer says so after a short
                // wait, instead of spinning for a minute.
                let (config, endpoints, authorization) = try await Self.within(
                    reachTimeout, of: host
                ) {
                    let config = try await auth.fetchConfig()
                    let endpoints = try await auth.discover(issuer: config.issuer)
                    let authorization = try await auth.startDeviceFlow(
                        endpoints: endpoints, clientId: config.cliClientId)
                    return (config, endpoints, authorization)
                }
                phase = .approving(authorization)
                let tokens = try await auth.pollForToken(
                    endpoints: endpoints, clientId: config.cliClientId,
                    authorization: authorization)
                store.save(tokens, host: host)
                remembered.value = host.baseURL.absoluteString
                try await enter(host: host, tokens: tokens)
            } catch is CancellationError {
                phase = .signedOut
            } catch {
                phase = .signedOut
                self.error = describe(error)
            }
        }
    }

    /// Opens the built-in demo: sample agents and threads kept in memory,
    /// with no install and no account behind them.
    public func tryDemo() {
        attempt?.cancel()
        error = nil
        remembered.demo = true
        enterDemo()
    }

    private func enterDemo() {
        let demo = DemoInstall()
        phase = .signedIn(
            Workspace(host: DemoInstall.host, http: demo, connector: demo, token: { "demo" }))
    }

    /// How long sign-in waits for the install to answer.
    public var reachTimeout: TimeInterval = 12

    private static func within<Value: Sendable>(
        _ seconds: TimeInterval, of host: PlatformHost,
        _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                let name = host.baseURL.host ?? host.baseURL.absoluteString
                throw AuthError.server(
                    "\(name) did not answer. Check the address, and that this phone can reach it.")
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    public func cancel() {
        attempt?.cancel()
        phase = .signedOut
    }

    public func signOut() async {
        // The screen changes now; the server hears about it behind it.
        let leaving = credentials
        credentials = nil
        remembered.demo = false
        phase = .signedOut
        if let leaving { Task.detached { await leaving.signOut() } }
    }

    /// Opens the workspace. What sign-in learned about the install is kept,
    /// so a restart shows the saved home list without waiting on the network.
    private func enter(host: PlatformHost, tokens: TokenSet) async throws {
        let auth = AuthClient(host: host, http: http)
        let saved: SavedAuth
        if let known = cache?.auth(host: host) {
            saved = known
        } else {
            let config = try await auth.fetchConfig()
            let endpoints = try await auth.discover(issuer: config.issuer)
            saved = SavedAuth(endpoints: endpoints, clientId: config.cliClientId)
            cache?.saveAuth(saved, host: host)
        }
        let credentials = Credentials(
            host: host, auth: auth, store: store, endpoints: saved.endpoints,
            clientId: saved.clientId, tokens: tokens)
        self.credentials = credentials
        phase = .signedIn(
            Workspace(
                host: host, http: http, connector: connector,
                token: { try await credentials.accessToken() }, cache: cache))
    }
}

/// The address of the install last signed in to.
public final class RememberedHost: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "platform.host"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var value: String? {
        get { defaults.string(forKey: key) }
        set { defaults.set(newValue, forKey: key) }
    }

    /// Whether the app was last left in the demo.
    public var demo: Bool {
        get { defaults.bool(forKey: "platform.demo") }
        set { defaults.set(newValue, forKey: "platform.demo") }
    }
}
