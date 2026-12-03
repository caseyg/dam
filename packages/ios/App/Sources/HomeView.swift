import PlatformAppCore
import PlatformKit
import SwiftUI

/// A Session to show: an existing one, or a new chat on an Agent.
struct SessionRoute: Hashable {
    let agentId: String
    let sessionId: String?
    let title: String
}

struct HomeView: View {
    @Bindable var workspace: Workspace
    let signOut: () -> Void

    @State private var path: [SessionRoute] = []
    @State private var showingApprovals = false
    @State private var showingNewChat = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let feed = workspace.feed
        NavigationStack(path: $path) {
            List {
                if let error = workspace.loadError {
                    Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }
                if !feed.looseApprovals.isEmpty {
                    Section {
                        Button {
                            showingApprovals = true
                        } label: {
                            Label(
                                "\(feed.looseApprovals.count) more waiting on you",
                                systemImage: "hand.raised.fill")
                        }
                    }
                }
                ForEach(HomeFeed.Section.allCases, id: \.self) { section in
                    let rows = feed.rows(in: section)
                    if !rows.isEmpty {
                        Section("\(section.rawValue) · \(rows.count)") {
                            ForEach(rows) { row in
                                NavigationLink(
                                    value: SessionRoute(
                                        agentId: row.item.agentId, sessionId: row.item.sessionId,
                                        title: row.title)
                                ) {
                                    SessionRow(row: row)
                                }
                                .swipeActions(edge: .leading) {
                                    Button {
                                        Task { await workspace.setPinned(!row.pinned, row) }
                                    } label: {
                                        Label(
                                            row.pinned ? "Unpin" : "Pin",
                                            systemImage: row.pinned ? "pin.slash" : "pin")
                                    }
                                    .tint(.orange)
                                }
                            }
                        }
                    }
                }
                if workspace.hasLoaded && feed.rows.isEmpty && feed.looseApprovals.isEmpty {
                    ContentUnavailableView(
                        "No sessions yet", systemImage: "bubble.left.and.bubble.right",
                        description: Text("Start a chat with one of your agents."))
                }
            }
            .overlay { if !workspace.hasLoaded && workspace.loadError == nil { ProgressView() } }
            .refreshable { await workspace.refresh() }
            .navigationTitle(title)
            .navigationDestination(for: SessionRoute.self) { route in
                SessionView(workspace: workspace, route: route)
            }
            .toolbar { toolbar(feed) }
            .sheet(isPresented: $showingApprovals) { ApprovalsView(workspace: workspace) }
            .sheet(isPresented: $showingNewChat) {
                AgentPicker(workspace: workspace) { agent in
                    showingNewChat = false
                    path.append(SessionRoute(agentId: agent.id, sessionId: nil, title: agent.name))
                }
            }
        }
        .task { await workspace.refresh() }
        .task { await workspace.followLiveEvents() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await workspace.refresh() } }
        }
    }

    private var title: String {
        workspace.agentFilter.flatMap { workspace.agent($0)?.name } ?? "All agents"
    }

    @ToolbarContentBuilder private func toolbar(_ feed: HomeFeed) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Picker("Agent", selection: $workspace.agentFilter) {
                    Text("All agents").tag(String?.none)
                    ForEach(workspace.agents) { agent in
                        Text(agent.name).tag(String?.some(agent.id))
                    }
                }
                Divider()
                Button("Sign out", role: .destructive, action: signOut)
            } label: {
                Image(systemName: "line.3.horizontal.decrease.circle")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showingApprovals = true
            } label: {
                Image(systemName: "bell")
                    .overlay(alignment: .topTrailing) {
                        let count = workspace.liveApprovals.count
                        if count > 0 {
                            Text("\(count)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(4)
                                .background(.red, in: Circle())
                                .offset(x: 8, y: -8)
                        }
                    }
            }
            .accessibilityLabel("Approvals, \(workspace.liveApprovals.count) waiting")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showingNewChat = true
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .accessibilityLabel("New chat")
        }
    }
}

struct SessionRow: View {
    let row: HomeFeed.Row

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            indicator.frame(width: 10)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title)
                    .font(.body.weight(row.item.isUnread ? .semibold : .regular))
                    .lineLimit(1)
                Text(row.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(row.needsYou ? .orange : .secondary)
                    .lineLimit(2)
            }
            Spacer()
            Text(row.item.lastActivity, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var indicator: some View {
        if row.needsYou {
            Circle().fill(.orange).frame(width: 9, height: 9)
        } else if row.item.working {
            ProgressView().controlSize(.mini)
        } else if row.item.isUnread {
            Circle().fill(.blue).frame(width: 9, height: 9)
        } else {
            Color.clear
        }
    }
}

struct AgentPicker: View {
    let workspace: Workspace
    let pick: (Agent) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(workspace.agents) { agent in
                Button {
                    pick(agent)
                } label: {
                    HStack {
                        Text(agent.name).foregroundStyle(.primary)
                        Spacer()
                        Text(stateLabel(agent.state)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("New chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func stateLabel(_ state: AgentState) -> String {
        switch state {
        case .running: return "Awake"
        case .starting, .preparingWorkspace: return "Starting"
        case .hibernating, .hibernated: return "Asleep"
        case .overBudget: return "Over budget"
        case .error: return "Error"
        case .unknown: return ""
        }
    }
}
