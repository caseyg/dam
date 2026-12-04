import XCTest
@testable import PlatformAppCore
import PlatformKit

@MainActor
final class DemoTests: XCTestCase {
    private func workspace(_ demo: DemoInstall) -> Workspace {
        Workspace(host: DemoInstall.host, http: demo, connector: demo, token: { "demo" })
    }

    func testTheDemoShowsAgentsThreadsAndAnApproval() async {
        let workspace = workspace(DemoInstall())
        await workspace.refresh()
        XCTAssertNil(workspace.loadError)
        XCTAssertEqual(workspace.agents.map(\.name), ["Scout", "Builder", "Editor"])
        XCTAssertEqual(workspace.liveApprovals.count, 1)
        XCTAssertEqual(workspace.threads(agentId: "scout").groups[.waiting]?.count, 1)
    }

    func testAThreadLoadsItsHistoryAndAnswersAMessage() async throws {
        let workspace = workspace(DemoInstall())
        await workspace.refresh()
        let model = SessionModel(workspace: workspace, agentId: "builder", sessionId: "export")
        await model.open()
        XCTAssertEqual(model.phase, .ready)
        for _ in 0..<50 where model.transcript.messages.isEmpty {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(model.transcript.messages.first?.role, .user)
        XCTAssertFalse(model.transcript.plan.isEmpty)

        model.draft = "Hello"
        await model.send()
        for _ in 0..<200 where model.transcript.messages.count < 4 || model.isWorking {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(model.transcript.messages.last?.role, .assistant)
        XCTAssertTrue(model.outbox.isEmpty)
        model.close()
    }

    func testFilesCanBeReadAndSaved() async throws {
        let workspace = workspace(DemoInstall())
        let home = try await workspace.api.directory(agentId: "scout", path: "")
        XCTAssertEqual(home.sorted.map(\.name), ["notes", "reading-list.md", "README.md", "todo.txt"])
        _ = try await workspace.api.write(agentId: "scout", path: "todo.txt", content: "Done", expectedMtimeMs: nil)
        let file = try await workspace.api.file(agentId: "scout", path: "todo.txt")
        XCTAssertEqual(file.content, "Done")
    }

    func testTheModelMenuSwitchesModelProviderAndThinking() async throws {
        let workspace = workspace(DemoInstall())
        await workspace.refresh()
        let model = SessionModel(workspace: workspace, agentId: "builder", sessionId: "export")
        await model.open()
        for _ in 0..<50 where model.modelMenu == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        var menu = try XCTUnwrap(model.modelMenu)
        XCTAssertEqual(menu.title, "Inkling Small 2 · CurveBender")
        XCTAssertEqual(menu.providers.map(\.displayName), ["CurveBender", "Anthropic"])
        XCTAssertEqual(menu.settings.map(\.name), ["Thinking"])

        await model.choose(menu.picking(model: menu.models[1]))
        menu = try XCTUnwrap(model.modelMenu)
        XCTAssertEqual(menu.title, "Inkling Large 2 · CurveBender")

        // A provider without the model starts on its first.
        await model.choose(menu.picking(provider: menu.providers[1]))
        menu = try XCTUnwrap(model.modelMenu)
        XCTAssertEqual(menu.title, "Claude Fable 5.2 · Anthropic")

        await model.choose(menu.picking("high", for: menu.settings[0]))
        XCTAssertNil(model.sendError)
        model.close()

        // The pick is the Agent's default, so the next thread opens on it.
        let saved = try await workspace.api.sessionPair(agentId: "builder")
        XCTAssertEqual(saved?.model, "anthropic/claude-fable-5-2")
        XCTAssertEqual(saved?.settings?["thinking"], "high")
    }

    func testAModelKeepsItsNameAcrossProviders() {
        XCTAssertEqual(ModelMenu.label(upstreamId: "claude-opus-5-5-20260101"), "Claude Opus 5.5")
        XCTAssertEqual(ModelMenu.label(upstreamId: "openai/gpt-5-mini"), "GPT 5 Mini")
    }
}
