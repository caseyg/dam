import PlatformAppCore
import PlatformKit
import SwiftUI

/// The signed-in app: one Agent at a time, on its latest thread.
/// The Agents and recent threads are in a drawer on the left; the Agent's
/// threads, grouped by status, are in a panel on the right.
struct AgentShell: View {
    @Bindable var workspace: Workspace
    let signOut: () -> Void

    @State private var agentId: String?
    /// The thread shown per Agent; nil shows a new thread.
    @State private var threads: [String: SessionRoute] = [:]
    @State private var newThread = UUID()
    @State private var drawer: Drawer = .closed
    @State private var showingApprovals = false
    @Environment(\.scenePhase) private var scenePhase

    enum Drawer { case closed, agents, overview }

    private var remembered: RememberedAgent { RememberedAgent(host: workspace.host) }
    private var agent: Agent? { agentId.flatMap(workspace.agent) }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let sidebarWidth = min(width * 0.84, 360)
            let overviewWidth = min(width * 0.92, 420)
            ZStack(alignment: .topLeading) {
                main
                    .offset(x: drawer == .agents ? sidebarWidth : drawer == .overview ? -width * 0.15 : 0)
                    .overlay {
                        if drawer != .closed {
                            Color.black.opacity(0.3).ignoresSafeArea()
                                .onTapGesture { close() }
                        }
                    }
                    .simultaneousGesture(edgeSwipe(width: width))
                Sidebar(
                    workspace: workspace, selected: agentId, signOut: signOut,
                    pick: { pick($0) }, open: { open($0) }, newThread: { startNewThread() },
                    showApprovals: { showingApprovals = true }
                )
                .frame(width: sidebarWidth)
                .offset(x: drawer == .agents ? 0 : -sidebarWidth - 20)
                .gesture(DragGesture().onEnded { if $0.translation.width < -60 { close() } })
                if let agent {
                    Overview(
                        workspace: workspace, agent: agent,
                        open: { open($0) }, newThread: { startNewThread() },
                        showApprovals: { showingApprovals = true }, close: { close() }
                    )
                    .frame(width: overviewWidth)
                    .offset(x: drawer == .overview ? width - overviewWidth : width + 20)
                    .gesture(DragGesture().onEnded { if $0.translation.width > 60 { close() } })
                }
            }
            .animation(.spring(duration: 0.3), value: drawer)
        }
        .sheet(isPresented: $showingApprovals) { ApprovalsView(workspace: workspace) }
        .task { await workspace.refresh() }
        .task { await workspace.followLiveEvents() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await workspace.refresh() } }
        }
        .onAppear(perform: chooseAgent)
        .onChange(of: workspace.agents) { chooseAgent() }
    }

    // MARK: The Agent's screen

    private var main: some View {
        NavigationStack {
            Group {
                if let agent {
                    let route = threads[agent.id]
                        ?? SessionRoute(agentId: agent.id, sessionId: nil, title: "New thread")
                    SessionView(workspace: workspace, route: route)
                        .id("\(agent.id)/\(route.sessionId ?? newThread.uuidString)")
                } else if workspace.hasLoaded {
                    ContentUnavailableView(
                        "No agents yet", systemImage: "person.crop.circle.badge.questionmark",
                        description: Text("Create an agent in the browser, then pull to refresh."))
                } else {
                    ProgressView()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                drawer = .agents
            } label: {
                Image(systemName: "line.3.horizontal")
            }
            .overlay(alignment: .topTrailing) {
                if othersNeedYou { Circle().fill(.orange).frame(width: 8, height: 8).offset(x: 4, y: -2) }
            }
            .accessibilityLabel("Agents")
        }
        ToolbarItem(placement: .principal) {
            if let agent {
                Button {
                    drawer = .overview
                } label: {
                    VStack(spacing: 1) {
                        HStack(spacing: 6) {
                            AgentIcon(agent: agent, size: 22)
                            Text(agent.name).font(.headline).foregroundStyle(.primary).lineLimit(1)
                        }
                        if let title = threads[agent.id]?.title {
                            Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .accessibilityLabel("\(agent.name), show threads")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                drawer = .overview
            } label: {
                Image(systemName: "checklist")
                    .overlay(alignment: .topTrailing) {
                        if needsYou {
                            Circle().fill(.blue).frame(width: 8, height: 8).offset(x: 4, y: -3)
                        }
                    }
            }
            .accessibilityLabel(needsYou ? "Threads, something waits on you" : "Threads")
            .disabled(agent == nil)
        }
    }

    private var needsYou: Bool {
        agentId.map { workspace.threads(agentId: $0).needsYou } ?? false
    }

    private var othersNeedYou: Bool {
        workspace.agents.contains { $0.id != agentId && workspace.threads(agentId: $0.id).needsYou }
    }

    // MARK: Moving around

    private func edgeSwipe(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 24).onEnded { value in
            guard drawer == .closed, abs(value.translation.height) < 80 else { return }
            if value.startLocation.x < 30, value.translation.width > 60 {
                drawer = .agents
            } else if value.startLocation.x > width - 30 || value.translation.width < -120 {
                if value.translation.width < -60 { drawer = .overview }
            }
        }
    }

    private func close() { drawer = .closed }

    private func chooseAgent() {
        guard agentId == nil || agent == nil else { return }
        guard
            let chosen = agentToOpen(
                remembered: remembered.value, agents: workspace.agents,
                attention: workspace.attention)
        else { return }
        pick(chosen, closing: false)
    }

    /// Shows an Agent on the thread last open there, else its latest.
    private func pick(_ agent: Agent, closing: Bool = true) {
        agentId = agent.id
        remembered.value = agent.id
        if threads[agent.id] == nil, let latest = workspace.threads(agentId: agent.id).latest {
            threads[agent.id] = SessionRoute(
                agentId: agent.id, sessionId: latest.item.sessionId, title: latest.title)
        }
        if closing { close() }
    }

    private func open(_ item: AttentionItem) {
        if let agent = workspace.agent(item.agentId) { pick(agent, closing: false) }
        let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        threads[item.agentId] = SessionRoute(
            agentId: item.agentId, sessionId: item.sessionId,
            title: title.isEmpty ? "New thread" : title)
        close()
    }

    private func startNewThread() {
        guard let agentId else { return }
        threads[agentId] = nil
        newThread = UUID()
        close()
    }
}

/// An Agent's mark: its initial on a colour picked from its id.
struct AgentIcon: View {
    let agent: Agent
    var size: CGFloat = 28

    private static let colors: [Color] = [.blue, .indigo, .purple, .pink, .orange, .teal, .green, .brown]

    var body: some View {
        let index = agent.id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        Text(agent.name.first.map { String($0).uppercased() } ?? "?")
            .font(.system(size: size * 0.5, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Self.colors[index % Self.colors.count].gradient, in: Circle())
            .accessibilityHidden(true)
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    let workspace: Workspace
    let selected: String?
    let signOut: () -> Void
    let pick: (Agent) -> Void
    let open: (AttentionItem) -> Void
    let newThread: () -> Void
    let showApprovals: () -> Void

    @State private var searching = false
    @State private var query = ""

    private var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Agents"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(appName).font(.title2.weight(.bold))
                Spacer()
                Button {
                    withAnimation { searching.toggle() }
                    if !searching { query = "" }
                } label: {
                    Image(systemName: searching ? "xmark" : "magnifyingglass")
                }
                .accessibilityLabel(searching ? "Stop searching" : "Search")
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            if searching {
                TextField("Search agents and threads", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            }
            List {
                Section("Agents") {
                    ForEach(agents) { agent in
                        Button {
                            pick(agent)
                        } label: {
                            HStack(spacing: 12) {
                                AgentIcon(agent: agent)
                                Text(agent.name).foregroundStyle(.primary).lineLimit(1)
                                Spacer()
                                if workspace.threads(agentId: agent.id).needsYou {
                                    Circle().fill(.orange).frame(width: 8, height: 8)
                                }
                                if !agent.state.isAwake {
                                    Image(systemName: "moon.zzz").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .listRowBackground(
                            agent.id == selected ? Color.accentColor.opacity(0.14) : Color.clear)
                    }
                }
                if !recents.isEmpty {
                    Section("Recents") {
                        ForEach(recents) { item in
                            Button {
                                open(item)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title?.isEmpty == false ? item.title! : "New thread")
                                        .foregroundStyle(.primary).lineLimit(1)
                                    Text(workspace.agent(item.agentId)?.name ?? "Agent")
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            .listRowBackground(Color.clear)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .refreshable { await workspace.refresh() }
            HStack {
                Menu {
                    Text(workspace.host.baseURL.host ?? workspace.host.baseURL.absoluteString)
                    Button("Approvals", systemImage: "hand.raised", action: showApprovals)
                    Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive, action: signOut)
                } label: {
                    Image(systemName: "person.crop.circle").font(.title2)
                }
                .accessibilityLabel("Account")
                Spacer()
                Button(action: newThread) {
                    Label("New thread", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.accentColor, in: Capsule())
                        .foregroundStyle(.white)
                }
                .disabled(selected == nil)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private var agents: [Agent] {
        guard !query.isEmpty else { return workspace.agents }
        return workspace.agents.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var recents: [AttentionItem] {
        let items = recentThreads(workspace.attention, limit: query.isEmpty ? 8 : 50)
        guard !query.isEmpty else { return items }
        return items.filter { ($0.title ?? "").localizedCaseInsensitiveContains(query) }
    }
}

// MARK: - Overview

/// One Agent's threads, grouped by who has the ball.
private struct Overview: View {
    let workspace: Workspace
    let agent: Agent
    let open: (AttentionItem) -> Void
    let newThread: () -> Void
    let showApprovals: () -> Void
    let close: () -> Void

    @State private var collapsed: Set<AgentThreads.Status> = []

    var body: some View {
        let threads = workspace.threads(agentId: agent.id)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AgentIcon(agent: agent)
                VStack(alignment: .leading, spacing: 0) {
                    Text(agent.name).font(.headline).lineLimit(1)
                    Text("Threads").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: newThread) {
                    Image(systemName: "square.and.pencil").font(.title3)
                }
                .accessibilityLabel("New thread")
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                }
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            List {
                if !threads.looseApprovals.isEmpty {
                    Section {
                        Button(action: showApprovals) {
                            Label(
                                threads.looseApprovals.count == 1
                                    ? threads.looseApprovals[0].headline
                                    : "\(threads.looseApprovals.count) decisions wait on you",
                                systemImage: "hand.raised.fill")
                        }
                        .tint(.orange)
                    }
                }
                ForEach(AgentThreads.Status.allCases, id: \.self) { status in
                    let rows = threads.rows(status)
                    if !rows.isEmpty {
                        Section(isExpanded: expanded(status)) {
                            ForEach(rows) { row in
                                Button { open(row.item) } label: { ThreadRow(row: row) }
                            }
                        } header: {
                            Text("\(status.rawValue) · \(rows.count)")
                        }
                    }
                }
                if threads.groups.values.allSatisfy(\.isEmpty) && threads.looseApprovals.isEmpty {
                    ContentUnavailableView {
                        Label("No threads yet", systemImage: "bubble.left.and.bubble.right")
                    } actions: {
                        Button("New thread", action: newThread)
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.sidebar)
            .refreshable { await workspace.refresh() }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private func expanded(_ status: AgentThreads.Status) -> Binding<Bool> {
        Binding(
            get: { !collapsed.contains(status) },
            set: { if $0 { collapsed.remove(status) } else { collapsed.insert(status) } })
    }
}

private struct ThreadRow: View {
    let row: AgentThreads.Row

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            icon.frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(row.title)
                        .font(.body.weight(row.item.isUnread ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(row.item.lastActivity, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let subtitle = row.subtitle {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var icon: some View {
        switch row.status {
        case .waiting:
            Image(systemName: "circle.lefthalf.filled").foregroundStyle(.orange)
        case .working:
            ProgressView().controlSize(.small)
        case .recent:
            Image(systemName: row.pinned ? "pin.fill" : "checkmark.circle")
                .foregroundStyle(row.item.isUnread ? Color.accentColor : Color.secondary)
        }
    }
}
