import XCTest
import PlatformKit
@testable import PlatformAppCore

final class AgentThreadsTests: XCTestCase {
    private func item(
        _ agent: String, _ session: String, minutesAgo: Double, working: Bool = false,
        mode: String = "chat"
    ) -> AttentionItem {
        AttentionItem(
            agentId: agent, sessionId: session, mode: mode, title: session,
            createdAt: "2026-12-01T00:00:00Z",
            activityAt: ISO8601DateFormatter().string(
                from: Date().addingTimeInterval(-minutesAgo * 60)),
            working: working)
    }

    private func approval(_ id: String, agent: String, session: String?) -> Approval {
        Approval(
            id: id, type: "ext_authz", agentId: agent, sessionId: session,
            payload: ["host": "api.github.com"], createdAt: "2026-12-01T00:00:00Z",
            expiresAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600)))
    }

    func testThreadsAreGroupedByWhoHasTheBall() {
        let attention = AttentionList(
            items: [
                item("a1", "deploy", minutesAgo: 3),
                item("a1", "papers", minutesAgo: 8),
                item("a1", "launch", minutesAgo: 1, working: true),
                item("a1", "old", minutesAgo: 300),
                item("a1", "job", minutesAgo: 0, mode: "task"),
                item("a2", "elsewhere", minutesAgo: 0),
            ],
            ownerQuestions: [
                OwnerQuestion(
                    id: "q", title: "Which week?", text: "Include Friday?", askedAt: "",
                    agentId: "a1", sessionId: "papers"),
            ])
        let threads = AgentThreads(
            agentId: "a1", attention: attention,
            approvals: [
                approval("p1", agent: "a1", session: "deploy"),
                approval("p2", agent: "a1", session: nil),
                approval("p3", agent: "a2", session: "elsewhere"),
            ])

        XCTAssertEqual(threads.rows(.waiting).map(\.item.sessionId), ["deploy", "papers"])
        XCTAssertEqual(threads.rows(.working).map(\.item.sessionId), ["launch"])
        XCTAssertEqual(threads.rows(.recent).map(\.item.sessionId), ["old"])
        XCTAssertEqual(threads.rows(.waiting)[0].subtitle, "Wants to access the network: api.github.com")
        XCTAssertEqual(threads.rows(.waiting)[1].subtitle, "Include Friday?")
        XCTAssertNil(threads.rows(.recent)[0].subtitle)
        XCTAssertEqual(threads.looseApprovals.map(\.id), ["p2"])
        XCTAssertTrue(threads.needsYou)
        XCTAssertEqual(threads.latest?.item.sessionId, "launch")
        XCTAssertEqual(threads.approvals(sessionId: "deploy").map(\.id), ["p1"])
    }

    func testTheAppOpensOnTheAgentPickedLast() {
        let agents = [
            Agent(id: "a1", name: "one", state: .running),
            Agent(id: "a2", name: "two", state: .hibernated),
        ]
        let attention = AttentionList(items: [
            item("a1", "x", minutesAgo: 60), item("a2", "y", minutesAgo: 1),
        ])
        XCTAssertEqual(agentToOpen(remembered: "a1", agents: agents, attention: attention)?.id, "a1")
        // Gone or never picked: the Agent with the newest thread.
        XCTAssertEqual(agentToOpen(remembered: "gone", agents: agents, attention: attention)?.id, "a2")
        XCTAssertEqual(agentToOpen(remembered: nil, agents: agents, attention: attention)?.id, "a2")
        XCTAssertEqual(
            agentToOpen(remembered: nil, agents: agents, attention: AttentionList(items: []))?.id, "a1")
        XCTAssertNil(agentToOpen(remembered: nil, agents: [], attention: attention))

        let defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)")!
        let remembered = RememberedAgent(host: PlatformHost("https://x.example")!, defaults: defaults)
        XCTAssertNil(remembered.value)
        remembered.value = "a2"
        XCTAssertEqual(
            RememberedAgent(host: PlatformHost("https://x.example")!, defaults: defaults).value, "a2")
        XCTAssertNil(RememberedAgent(host: PlatformHost("https://y.example")!, defaults: defaults).value)
    }

    func testRecentsSpanAgentsNewestFirst() {
        let attention = AttentionList(items: [
            item("a1", "x", minutesAgo: 60), item("a2", "y", minutesAgo: 1),
            item("a1", "z", minutesAgo: 5), item("a1", "t", minutesAgo: 0, mode: "task"),
        ])
        XCTAssertEqual(recentThreads(attention, limit: 2).map(\.sessionId), ["y", "z"])
    }
}
