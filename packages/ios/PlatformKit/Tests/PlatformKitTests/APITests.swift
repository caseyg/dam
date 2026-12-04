import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import PlatformKit

final class APITests: XCTestCase {
    func testHostAddresses() {
        XCTAssertEqual(PlatformHost("dam.example.com/")?.baseURL.absoluteString, "https://dam.example.com")
        XCTAssertNil(PlatformHost("ftp://x"))
        let host = PlatformHost("http://localhost:4444")!
        XCTAssertEqual(
            host.webSocket("/api/trpc-ws", query: [("a", "b c+d")]).absoluteString,
            "ws://localhost:4444/api/trpc-ws?a=b%20c%2Bd")
    }

    func testQuerySendsInputAndBearerAndDecodesResult() async throws {
        let http = FakeHTTP { _, _ in
            (200, #"{"result":{"data":[{"id":"ap1","type":"web_search","agentId":"a1","sessionId":null,"payload":{"kind":"web_search","query":"swift + acp"},"createdAt":"2026-12-03T10:00:00Z","expiresAt":"2999-01-01T00:00:00Z","resolvedAt":null,"verdict":null,"status":"pending"}]}}"#)
        }
        let api = PlatformAPI(host: testHost, http: http, token: { "tok" })
        let approvals = try await api.pendingApprovals()

        XCTAssertEqual(approvals.map(\.id), ["ap1"])
        XCTAssertEqual(approvals[0].detail, "swift + acp")
        let request = http.requests[0]
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/trpc/approvals.listForOwner")
        XCTAssertEqual(queryInput(request), ["status": "pending"])
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
    }

    func testFilesAreReadFromTheAgentsOwnRuntime() async throws {
        let http = FakeHTTP { request, _ in
            request.url!.path.hasSuffix("files.listDirs")
                ? (200, #"{"result":{"data":{"results":[{"path":"work","ok":true,"entries":[{"name":"b.md","type":"file"},{"name":"src","type":"dir"},{"name":"a.md","type":"file"}]}]}}}"#)
                : (200, ##"{"result":{"data":{"path":"work/a.md","content":"# Hi","binary":false,"mimeType":"text/markdown","mtimeMs":1}}}"##)
        }
        let api = PlatformAPI(host: testHost, http: http, token: { "tok" })

        let listing = try await api.directory(agentId: "a1", path: "work")
        XCTAssertEqual(listing.sorted.map(\.name), ["src", "a.md", "b.md"])
        XCTAssertEqual(http.requests[0].url?.path, "/api/agents/a1/trpc/files.listDirs")
        XCTAssertEqual(queryInput(http.requests[0]), ["paths": ["work"]])

        let file = try await api.file(agentId: "a1", path: "work/a.md")
        XCTAssertEqual(file.content, "# Hi")
        XCTAssertEqual(queryInput(http.requests[1]), ["path": "work/a.md"])
        XCTAssertTrue(file.isMarkdown)
        XCTAssertEqual(file.mtimeMs, 1)
    }

    func testAnArtifactOpensAtItsShareLinkElseItsPageInTheApp() throws {
        let decode = { (json: String) in
            try JSONDecoder().decode(LibraryArtifact.self, from: Data(json.utf8))
        }
        let shared = try decode(
            #"{"id":"ar1","title":"Plan","kind":"markdown","fileName":"plan.md","shareUrl":"https://dam.example.com/a/xyz"}"#)
        let personal = try decode(
            #"{"id":"ar 2","title":"Plan","kind":"html","fileName":"plan.html","shareUrl":null}"#)
        XCTAssertEqual(shared.webURL(host: testHost).absoluteString, "https://dam.example.com/a/xyz")
        XCTAssertEqual(
            personal.webURL(host: testHost).absoluteString,
            testHost.baseURL.absoluteString + "/artifacts/ar%202/view")
    }

    func testDenyAllAndRenamePostWhatTheBrowserDoes() async throws {
        let http = FakeHTTP { _, _ in (200, #"{"result":{"data":null}}"#) }
        let api = PlatformAPI(host: testHost, http: http, token: { "tok" })

        try await api.dismissApprovals(ids: ["ap1", "ap2"])
        try await api.rename(agentId: "a1", to: "Ops")

        XCTAssertEqual(http.requests[0].url?.path, "/api/trpc/approvals.dismissMany")
        XCTAssertEqual(
            JSONValue.parse(String(decoding: http.requests[0].httpBody!, as: UTF8.self)),
            ["ids": ["ap1", "ap2"]])
        XCTAssertEqual(http.requests[1].url?.path, "/api/trpc/agents.update")
        XCTAssertEqual(
            JSONValue.parse(String(decoding: http.requests[1].httpBody!, as: UTF8.self)),
            ["id": "a1", "name": "Ops"])
    }

    func testAvatarIsSavedAsTheWebSavesItAndUnlocksAreRead() async throws {
        let http = FakeHTTP { request, _ in
            request.url?.path.hasSuffix("gettingStarted.progress") == true
                ? (200, #"{"result":{"data":{"unlocks":[{"character":"wave"},{"character":"nope"},{"character":"lens"}],"dismissed":false}}}"#)
                : (200, #"{"result":{"data":null}}"#)
        }
        let api = PlatformAPI(host: testHost, http: http, token: { "tok" })

        try await api.setAvatar(agentId: "a1", to: .tower)
        let unlocked = try await api.unlockedAvatars()

        XCTAssertEqual(http.requests[0].url?.path, "/api/trpc/agents.update")
        XCTAssertEqual(
            JSONValue.parse(String(decoding: http.requests[0].httpBody!, as: UTF8.self)),
            ["id": "a1", "avatar": "tower"])
        XCTAssertEqual(unlocked, [.wave, .lens])
        XCTAssertEqual(AvatarCharacter.offered(unlocked: unlocked, current: .stack), [.stack, .wave, .lens])
        XCTAssertEqual(AvatarCharacter.offered(unlocked: nil, current: .stack), AvatarCharacter.allCases)
    }

    func testMutationPostsJSONAndMapsRefusal() async throws {
        let http = FakeHTTP { _, _ in
            (403, #"{"error":{"message":"Not yours","code":-32003,"data":{"code":"FORBIDDEN","httpStatus":403}}}"#)
        }
        let api = PlatformAPI(host: testHost, http: http, token: { "tok" })
        let approval = Approval(
            id: "ap1", type: "ext_authz", agentId: "a1", createdAt: "", expiresAt: "")
        do {
            try await api.answer(approval, with: .allowAlways)
            XCTFail("expected a refusal")
        } catch let error as TRPCError {
            XCTAssertEqual(error.code, "FORBIDDEN")
            XCTAssertEqual(error.message, "Not yours")
        }
        let request = http.requests[0]
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/trpc/approvals.approvePermanent")
        XCTAssertEqual(
            request.httpBody.flatMap { JSONValue.parse(String(decoding: $0, as: UTF8.self)) },
            ["id": "ap1"])
    }

    func testVoidMutationDecodesMissingData() async throws {
        let http = FakeHTTP { _, _ in (200, #"{"result":{}}"#) }
        let api = PlatformAPI(host: testHost, http: http, token: { "tok" })
        try await api.setPinned(true, agentId: "a1", sessionId: "s1")
        XCTAssertEqual(http.requests[0].url?.path, "/api/trpc/sessionPins.pin")
    }

    func testAgentDecodingToleratesUnknownStateAndFields() throws {
        let json = #"[{"id":"a1","name":"dev","state":"brand_new","features":{},"error":null}]"#
        let agents = try JSONDecoder().decode([Agent].self, from: Data(json.utf8))
        XCTAssertEqual(agents[0].state, .unknown)
    }

    func testToolApprovalOffersOnlyWhatTheHarnessOffered() {
        let approval = Approval(
            id: "1", type: "acp_native", agentId: "a",
            payload: ["kind": "acp_native", "toolName": "Bash",
                      "options": [["optionId": "y", "kind": "allow_once"],
                                  ["optionId": "n", "kind": "reject_once"]]],
            createdAt: "", expiresAt: "")
        XCTAssertEqual(approval.actions, [.allowOnce, .deny])
        let network = Approval(id: "2", type: "ext_authz", agentId: "a", createdAt: "", expiresAt: "")
        XCTAssertEqual(network.actions, [.allowOnce, .allowAlways, .deny, .denyAlways])
        XCTAssertTrue(ApprovalAction.allowAlways.needsConfirmation(for: network))
        XCTAssertFalse(ApprovalAction.allowOnce.needsConfirmation(for: network))
    }

    func testLiveEventsHandshakeAndEvents() async throws {
        let socket = FakeSocket()
        socket.onSend = { socket, frame, text in
            if frame?["method"]?.stringValue == "subscription" {
                socket.push(["id": 1, "result": ["type": "started"]])
                socket.push("PING")
                socket.push(["id": 1, "result": ["type": "data", "data": ["topic": "approvals", "agentId": "a1"]]])
                socket.push(["id": 1, "result": ["type": "stopped"]])
            }
        }
        let stream = LiveEventStream(host: testHost, connector: socket, token: { "tok" })
        var seen: [LiveEvent] = []
        for try await event in stream.events() { seen.append(event) }

        XCTAssertEqual(seen, [.sync, .approvals(agentId: "a1")])
        XCTAssertEqual(
            socket.connectedURL?.absoluteString,
            "wss://dam.example.com/api/trpc-ws?connectionParams=1")
        XCTAssertEqual(socket.sentJSON[0], ["method": "connectionParams", "data": ["token": "tok"]])
        XCTAssertEqual(socket.sentJSON[1].at("params", "path"), "events.owner")
        XCTAssertTrue(socket.sent.contains("PONG"))
    }
}

final class AuthTests: XCTestCase {
    private let endpoints = OIDCEndpoints(
        tokenEndpoint: URL(string: "https://kc.example.com/token")!,
        deviceAuthorizationEndpoint: URL(string: "https://kc.example.com/device")!,
        revocationEndpoint: nil)

    func testDeviceFlowPollsUntilApproved() async throws {
        let http = FakeHTTP { request, index in
            if request.url?.path == "/device" {
                return (200, #"{"device_code":"dc","user_code":"ABCD","verification_uri":"https://kc.example.com/verify","verification_uri_complete":"https://kc.example.com/verify?user_code=ABCD","expires_in":600,"interval":5}"#)
            }
            switch index {
            case 1: return (400, #"{"error":"authorization_pending"}"#)
            case 2: return (400, #"{"error":"slow_down"}"#)
            default: return (200, #"{"access_token":"at","refresh_token":"rt","expires_in":300}"#)
            }
        }
        let auth = AuthClient(host: testHost, http: http)
        let authorization = try await auth.startDeviceFlow(endpoints: endpoints, clientId: "platform-cli")
        XCTAssertEqual(authorization.approvalURL.query, "user_code=ABCD")

        let waits = Waits()
        let tokens = try await auth.pollForToken(
            endpoints: endpoints, clientId: "platform-cli", authorization: authorization,
            sleep: { waits.add($0) })
        XCTAssertEqual(tokens.accessToken, "at")
        XCTAssertEqual(tokens.refreshToken, "rt")
        // `slow_down` lengthens every later wait by five seconds.
        XCTAssertEqual(waits.values, [5, 5, 10])
        let body = String(decoding: http.requests[1].httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code"))
        XCTAssertTrue(body.contains("device_code=dc"))
    }

    func testDeviceFlowReportsRefusal() async {
        let http = FakeHTTP { _, _ in (400, #"{"error":"access_denied"}"#) }
        let auth = AuthClient(host: testHost, http: http)
        let authorization = DeviceAuthorization(
            deviceCode: "dc", userCode: "A", verificationURI: URL(string: "https://x")!,
            verificationURIComplete: nil, expiresIn: 600, interval: 1)
        do {
            _ = try await auth.pollForToken(
                endpoints: endpoints, clientId: "c", authorization: authorization, sleep: { _ in })
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? AuthError, .denied)
        }
    }

    func testCredentialsRefreshOnceForConcurrentCallersAndPersist() async throws {
        let http = FakeHTTP { _, _ in
            (200, #"{"access_token":"fresh","expires_in":300}"#)
        }
        let store = InMemoryTokenStore()
        let now = Date()
        let credentials = Credentials(
            host: testHost, auth: AuthClient(host: testHost, http: http), store: store,
            endpoints: endpoints, clientId: "c",
            tokens: TokenSet(accessToken: "stale", refreshToken: "rt", expiresAt: now.addingTimeInterval(10)))

        async let first = credentials.accessToken(now: now)
        async let second = credentials.accessToken(now: now)
        let tokens = try await [first, second]

        XCTAssertEqual(tokens, ["fresh", "fresh"])
        XCTAssertEqual(http.requests.count, 1)
        // Keycloak left the refresh token out, so the old one is kept.
        XCTAssertEqual(store.load(host: testHost)?.refreshToken, "rt")
    }

    func testCredentialsSignOutWhenRefreshTokenIsRejected() async {
        let http = FakeHTTP { _, _ in (400, #"{"error":"invalid_grant"}"#) }
        let store = InMemoryTokenStore()
        let stale = TokenSet(accessToken: "stale", refreshToken: "rt", expiresAt: .distantPast)
        store.save(stale, host: testHost)
        let credentials = Credentials(
            host: testHost, auth: AuthClient(host: testHost, http: http), store: store,
            endpoints: endpoints, clientId: "c", tokens: stale)
        do {
            _ = try await credentials.accessToken()
            XCTFail("expected sign-out")
        } catch {
            XCTAssertEqual(error as? AuthError, .signedOut)
        }
        XCTAssertNil(store.load(host: testHost))
    }
}

final class Waits: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [TimeInterval] = []
    func add(_ value: TimeInterval) {
        lock.lock(); recorded.append(value); lock.unlock()
    }
    var values: [TimeInterval] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }
}
