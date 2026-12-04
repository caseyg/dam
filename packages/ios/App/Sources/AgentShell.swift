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
    /// The first message of the new thread, when one was started by sending.
    @State private var firstMessage: FirstMessage?
    @State private var drawer: Drawer = .closed
    @State private var showingApprovals = false
    /// Which page of the Agent's drawer shows.
    @State private var page: Overview.Page = .threads
    /// The name being typed for an Agent, while it is renamed.
    @State private var renaming: String?
    @State private var renameError: String?
    /// The Agent whose icon is being picked.
    @State private var pickingIcon: Agent?
    /// The open thread's todos, and whether they are laid over it.
    @State private var plan: [PlanEntry] = []
    @State private var showingTodos = false
    @Environment(\.scenePhase) private var scenePhase

    enum Drawer { case closed, agents, overview }

    struct FirstMessage: Equatable {
        let agentId: String
        let thread: UUID
        let text: String
    }

    private var remembered: RememberedAgent { RememberedAgent(host: workspace.host) }
    private var agent: Agent? { agentId.flatMap(workspace.agent) }

    var body: some View {
        // The panels are built here and handed over as values, so a drag,
        // whose state lives in the deck, moves them without redrawing them.
        DrawerDeck(
            drawer: $drawer, hasTrailing: agent != nil,
            side: Sidebar(
                workspace: workspace, selected: agentId, signOut: signOut,
                pick: { pick($0) }, open: { open($0) }, newThread: { startNewThread() },
                showApprovals: { showingApprovals = true }
            )
            .equatable(),
            main: main,
            trailing: overview
        )
        .background(Theme.sidebar.ignoresSafeArea())
        .tint(Theme.tint)
        .sheet(isPresented: $showingApprovals) { ApprovalsView(workspace: workspace) }
        .sheet(item: $pickingIcon) { AvatarPicker(workspace: workspace, agent: $0) }
        .alert(
            "Rename agent",
            isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
        ) {
            TextField("Name", text: Binding(get: { renaming ?? "" }, set: { renaming = $0 }))
            Button("Cancel", role: .cancel) {}
            Button("Rename") { rename(to: renaming ?? "") }
        }
        .alert(
            "Could not rename",
            isPresented: Binding(get: { renameError != nil }, set: { if !$0 { renameError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(renameError ?? "")
        }
        .task { await workspace.refresh() }
        .task { await workspace.followLiveEvents() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await workspace.refresh() } }
        }
        .onAppear(perform: chooseAgent)
        .onChange(of: workspace.agents) { chooseAgent() }
    }

    @ViewBuilder private var overview: some View {
        if let agent {
            Overview(
                workspace: workspace, agent: agent, current: threads[agent.id]?.sessionId,
                page: page, setPage: { page = $0 },
                open: { open($0) }, newThread: { startNewThread() },
                showApprovals: { showingApprovals = true }, close: { show(.closed) }
            )
            .equatable()
        }
    }

    // MARK: The Agent's screen

    private var main: some View {
        Group {
            if let agent {
                let route = threads[agent.id]
                    ?? SessionRoute(agentId: agent.id, sessionId: nil, title: "New thread")
                let first = route.sessionId == nil ? firstMessage : nil
                SessionView(
                    workspace: workspace, route: route,
                    firstMessage: first?.agentId == agent.id && first?.thread == newThread
                        ? first?.text : nil,
                    firstMessageSent: { firstMessage = nil },
                    sendAsNewThread: { startNewThread(sending: $0) }
                )
                .id("\(agent.id)/\(route.sessionId ?? newThread.uuidString)")
                .transition(.opacity)
            } else if workspace.hasLoaded {
                ContentUnavailableView(
                    "No agents yet", systemImage: "person.crop.circle.badge.questionmark",
                    description: Text("Create an agent in the browser, then pull to refresh."))
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onPreferenceChange(ThreadPlanKey.self) { entries in
            plan = entries
            if entries.isEmpty { showingTodos = false }
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .overlay(alignment: .top) {
            if showingTodos, let agent, !plan.isEmpty {
                ZStack(alignment: .top) {
                    // A tap anywhere else puts the todos away.
                    Color.black.opacity(0.001).ignoresSafeArea()
                        .onTapGesture { toggleTodos() }
                    TodosCard(
                        title: threads[agent.id]?.title ?? agent.name, entries: plan,
                        menu: { agentMenu(agent) }, close: { toggleTodos() }
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 2)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            }
        }
        .background(Theme.canvas.ignoresSafeArea())
    }

    private func toggleTodos() {
        if !showingTodos { dismissKeyboard() }
        withAnimation(.snappy(duration: 0.28)) { showingTodos.toggle() }
    }

    /// The same three controls on every thread: the Agents on the left, the
    /// Agent and its thread in the middle, the Agent's threads on the right.
    private var header: some View {
        HStack {
            GlassCircleButton(
                systemImage: "line.3.horizontal", label: "Agents",
                badge: othersNeedYou ? Theme.attention : nil
            ) { show(.agents) }
            Spacer()
            GlassCircleButton(
                systemImage: "list.bullet",
                label: needsYou ? "Threads, something waits on you" : "Threads",
                badge: needsYou ? Theme.attention : nil
            ) { show(.overview) }
            .disabled(agent == nil)
        }
        .overlay {
            if let agent {
                // A thread with todos opens them from its name, as Claude
                // does; one without offers the Agent's menu.
                Group {
                    if plan.isEmpty {
                        Menu {
                            agentMenu(agent)
                        } label: {
                            capsule(agent)
                        }
                        .menuStyle(.button)
                        .accessibilityLabel("\(agent.name), agent menu")
                    } else {
                        Button {
                            toggleTodos()
                        } label: {
                            capsule(agent)
                        }
                        .accessibilityLabel(
                            "\(agent.name), todos, \(plan.done) of \(plan.count) done")
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 56)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .background {
            LinearGradient(
                stops: [.init(color: Theme.canvas, location: 0.55), .init(color: Theme.canvas.opacity(0), location: 1)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        }
    }

    /// The Agent and its thread in the middle of the header, with how far
    /// the thread's todos are when it has any.
    private func capsule(_ agent: Agent) -> some View {
        HStack(spacing: 8) {
            AgentIcon(character: workspace.avatar(of: agent), awake: !agent.state.isAsleep, size: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text(agent.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let title = threads[agent.id]?.title {
                    Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if plan.isEmpty {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.tertiary)
            } else {
                HStack(spacing: 4) {
                    TodoRing(entries: plan)
                    Text("\(plan.done)/\(plan.count)")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                .animation(.smooth(duration: 0.25), value: plan.done)
            }
        }
        .foregroundStyle(.primary)
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .frame(height: 44)
        .glass(in: Capsule())
    }

    /// What the Agent's name in the header offers: where it stands, its
    /// pages, and the few things done to an Agent itself.
    @ViewBuilder private func agentMenu(_ agent: Agent) -> some View {
        let waiting = workspace.liveApprovals.filter { $0.agentId == agent.id }.count
        Section(agent.state.note ?? "Awake") {
            Button("Threads", systemImage: "bubble.left.and.bubble.right") { show(.overview, page: .threads) }
            Button("Library", systemImage: "folder") { show(.overview, page: .library) }
            Button(
                waiting == 0 ? "Approvals" : "Approvals, \(waiting) waiting", systemImage: "hand.raised"
            ) { showingApprovals = true }
        }
        Section {
            Button("New thread", systemImage: "plus") { startNewThread() }
            if agent.state.isAsleep {
                Button("Wake", systemImage: "sunrise") {
                    Task {
                        try? await workspace.api.wake(agentId: agent.id)
                        await workspace.refresh()
                    }
                }
            }
            Button("Rename", systemImage: "pencil") { renaming = agent.name }
            Button("Change icon", systemImage: "face.smiling") { pickingIcon = agent }
        }
    }

    private func rename(to name: String) {
        guard let agent else { return }
        Task { renameError = await workspace.rename(agent, to: name) }
    }

    private var needsYou: Bool {
        agentId.map { workspace.threads(agentId: $0).needsYou } ?? false
    }

    private var othersNeedYou: Bool {
        workspace.agents.contains { $0.id != agentId && workspace.threads(agentId: $0.id).needsYou }
    }

    // MARK: Moving around

    private func show(_ target: Drawer, page: Overview.Page? = nil) {
        if target != .closed { dismissKeyboard() }
        if let page { self.page = page }
        withAnimation(.snappy(duration: 0.32)) { drawer = target }
    }

    private func close() { show(.closed) }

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

    /// Shows a new thread on the Agent. With text, the thread starts by
    /// sending it.
    private func startNewThread(sending text: String? = nil) {
        guard let agentId else { return }
        // The old thread fades into the new one instead of cutting to it.
        withAnimation(.smooth(duration: 0.28)) {
            threads[agentId] = nil
            newThread = UUID()
            firstMessage = text.map { FirstMessage(agentId: agentId, thread: newThread, text: $0) }
        }
        close()
    }
}

// MARK: - The drawers

@MainActor
private func dismissKeyboard() {
    UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// The three panels and the drag between them: the Agents under the
/// conversation on the left, the Agent's threads as a page on the right.
/// The drag is this view's own state and the panels arrive already built,
/// so a moving finger changes three offsets and redraws no panel.
private struct DrawerDeck<Side: View, Main: View, Trailing: View>: View {
    @Binding var drawer: AgentShell.Drawer
    let hasTrailing: Bool
    let side: Side
    let main: Main
    let trailing: Trailing

    @GestureState(resetTransaction: Transaction(animation: .snappy(duration: 0.32)))
    private var pan = Pan()
    @State private var lastPan = PanAxis()

    /// A drag in progress: which way it was judged to go, and how far.
    struct Pan: Equatable {
        var sideways: Bool?
        var distance: CGFloat = 0
    }

    /// Whether the drag that just ended was a sideways one. A plain box: it
    /// is written while the gesture updates, which must not redraw anything.
    final class PanAxis {
        var sideways = false
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let sidebarWidth = min(width * 0.86, 380)
            let x = position(width: width, sidebarWidth: sidebarWidth)
            // How far each drawer is open, 0 to 1.
            let agentsOpen = max(0, x) / sidebarWidth
            let overviewOpen = max(0, -x) / width
            ZStack(alignment: .topLeading) {
                side
                    .frame(width: sidebarWidth)
                    .offset(x: (agentsOpen - 1) * sidebarWidth * 0.25)
                    .opacity(agentsOpen > 0 ? 1 : 0)
                    .accessibilityHidden(drawer != .agents)

                main
                    .overlay {
                        Color.black.opacity(0.28 * max(agentsOpen, overviewOpen)).ignoresSafeArea()
                            .allowsHitTesting(drawer != .closed)
                            .onTapGesture { show(.closed) }
                    }
                    .overlay {
                        // Rounds the conversation's corners while it stands
                        // aside, by painting over them: masking it instead
                        // would draw the whole conversation offscreen on
                        // every frame of the slide.
                        CornerCaps(radius: 38).fill(Theme.sidebar, style: FillStyle(eoFill: true))
                            .ignoresSafeArea()
                            .opacity(agentsOpen > 0 ? 1 : 0)
                            .allowsHitTesting(false)
                    }
                    .offset(x: x >= 0 ? x : x * 0.3)
                    .accessibilityHidden(drawer != .closed)

                trailing
                    .frame(width: width)
                    .offset(x: width + min(x, 0))
                    .opacity(overviewOpen > 0 ? 1 : 0)
                    .accessibilityHidden(drawer != .overview)
            }
            .simultaneousGesture(panning(width: width, sidebarWidth: sidebarWidth))
        }
    }

    /// Where the conversation sits: 0 at rest, to the right while the
    /// Agents show, a screen to the left while the threads do. A drag adds
    /// to it, so the panels follow the finger.
    private func position(width: CGFloat, sidebarWidth: CGFloat) -> CGFloat {
        let rest: CGFloat = drawer == .agents ? sidebarWidth : drawer == .overview ? -width : 0
        return min(max(rest + pan.distance, hasTrailing ? -width : 0), sidebarWidth)
    }

    private func panning(width: CGFloat, sidebarWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($pan) { value, pan, _ in
                if pan.sideways == nil {
                    let moved = value.translation
                    let sideways = abs(moved.width) > abs(moved.height) * 1.4 && DrawerLock.scrolling == 0
                    pan.sideways = sideways
                    lastPan.sideways = sideways
                    if sideways { dismissKeyboard() }
                }
                if pan.sideways == true { pan.distance = value.translation.width }
            }
            .onEnded { value in
                guard lastPan.sideways else { return }
                lastPan.sideways = false
                // Settle where a flick would carry it, one stop at most.
                let rest: CGFloat = drawer == .agents ? sidebarWidth : drawer == .overview ? -width : 0
                let landing = rest + value.predictedEndTranslation.width
                let target: AgentShell.Drawer
                switch drawer {
                case .closed:
                    target = landing > sidebarWidth / 2 ? .agents
                        : landing < -width / 2 && hasTrailing ? .overview : .closed
                case .agents: target = landing < sidebarWidth / 2 ? .closed : .agents
                case .overview: target = landing > -width / 2 ? .closed : .overview
                }
                show(target)
            }
    }

    private func show(_ target: AgentShell.Drawer) {
        if target != .closed { dismissKeyboard() }
        withAnimation(.snappy(duration: 0.32)) { drawer = target }
    }
}

/// Everything outside a rounded rectangle: the four corner pieces, when
/// filled with the even-odd rule.
private struct CornerCaps: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
        return path
    }
}

// MARK: - Sidebar

private struct Sidebar: View, Equatable {
    let workspace: Workspace
    let selected: String?
    let signOut: () -> Void
    let pick: (Agent) -> Void
    let open: (AttentionItem) -> Void
    let newThread: () -> Void
    let showApprovals: () -> Void

    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    /// The closures only reach the shell's state, which outlives any one
    /// copy of them, so two sidebars showing the same thing are the same.
    nonisolated static func == (a: Sidebar, b: Sidebar) -> Bool {
        a.workspace === b.workspace && a.selected == b.selected
    }

    private var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Agents"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(appName).font(.system(size: 28, weight: .bold))
                Spacer()
                GlassCircleButton(
                    systemImage: searching ? "xmark" : "magnifyingglass",
                    label: searching ? "Stop searching" : "Search"
                ) {
                    withAnimation(.snappy(duration: 0.25)) { searching.toggle() }
                    searchFocused = searching
                    if !searching { query = "" }
                }
            }
            .padding(.leading, 24)
            .padding(.trailing, 16)
            .padding(.top, 4)
            .padding(.bottom, 8)
            if searching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search agents and threads", text: $query)
                        .focused($searchFocused)
                        .autocorrectionDisabled()
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(Theme.surface, in: Capsule())
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    SectionTitle("Agents")
                    ForEach(agents) { agent in
                        Button {
                            pick(agent)
                        } label: {
                            HStack(spacing: 12) {
                                AgentIcon(
                                    character: workspace.avatar(of: agent),
                                    awake: !agent.state.isAsleep, size: 36)
                                Text(agent.name)
                                    .font(.body.weight(agent.id == selected ? .semibold : .regular))
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                if workspace.threads(agentId: agent.id).needsYou {
                                    Circle().fill(Theme.attention).frame(width: 8, height: 8)
                                        .accessibilityLabel("Waiting on you")
                                } else if let note = agent.state.note {
                                    Text(note).font(.footnote).foregroundStyle(.tertiary)
                                }
                            }
                        }
                        .buttonStyle(RowButtonStyle(selected: agent.id == selected))
                    }
                    if !recents.isEmpty {
                        SectionTitle("Recents")
                        ForEach(recents) { item in
                            Button {
                                open(item)
                            } label: {
                                HStack(spacing: 10) {
                                    ThreadGlyph(item: item)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title?.isEmpty == false ? item.title! : "New thread")
                                            .font(.callout.weight(item.isUnread ? .semibold : .regular))
                                            .lineLimit(1)
                                        Text(workspace.agent(item.agentId)?.name ?? "Agent")
                                            .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                            .buttonStyle(RowButtonStyle())
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 96)
            }
            .scrollDismissesKeyboard(.immediately)
            .refreshable { await workspace.refresh() }
        }
        .overlay(alignment: .bottom) {
            HStack {
                Menu {
                    Text(workspace.host.baseURL.host ?? workspace.host.baseURL.absoluteString)
                    Button("Approvals", systemImage: "hand.raised", action: showApprovals)
                    Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive, action: signOut)
                } label: {
                    Image(systemName: "person")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .glass(in: Circle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .accessibilityLabel("Account")
                Spacer()
                NewThreadPill(action: newThread).disabled(selected == nil)
            }
            .padding(.horizontal, 16)
            .padding(.top, 28)
            .padding(.bottom, 8)
            .background { BottomFade() }
        }
        .background(Theme.sidebar.ignoresSafeArea())
    }

    private var agents: [Agent] {
        guard !query.isEmpty else { return workspace.agents }
        return workspace.agents.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var recents: [AttentionItem] {
        let items = workspace.recentThreads(limit: query.isEmpty ? 8 : 50)
        guard !query.isEmpty else { return items }
        return items.filter { ($0.title ?? "").localizedCaseInsensitiveContains(query) }
    }
}

/// A quiet heading over a run of rows.
struct SectionTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.top, 18)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Lets the rows fade out under the controls at the bottom of a drawer.
private struct BottomFade: View {
    var body: some View {
        LinearGradient(
            stops: [.init(color: Theme.sidebar.opacity(0), location: 0), .init(color: Theme.sidebar, location: 0.45)],
            startPoint: .top, endPoint: .bottom
        )
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
    }
}

// MARK: - Overview

/// One Agent's threads, grouped by who has the ball, and its library. It
/// comes in from the right as a page of its own, with the way back at the
/// top left.
private struct Overview: View, Equatable {
    let workspace: Workspace
    let agent: Agent
    /// The thread open behind this page.
    let current: String?
    let page: Page
    let setPage: (Page) -> Void
    let open: (AttentionItem) -> Void
    let newThread: () -> Void
    let showApprovals: () -> Void
    let close: () -> Void

    @State private var collapsed: Set<AgentThreads.Status> = []

    enum Page: String, CaseIterable {
        case threads = "Threads"
        case library = "Library"
    }

    nonisolated static func == (a: Overview, b: Overview) -> Bool {
        a.workspace === b.workspace && a.agent == b.agent && a.current == b.current && a.page == b.page
    }

    var body: some View {
        let threads = workspace.threads(agentId: agent.id)
        VStack(spacing: 0) {
            HStack {
                GlassCircleButton(systemImage: "chevron.left", label: "Back to the thread", action: close)
                Spacer()
                // Keeps the title centred.
                Color.clear.frame(width: 44, height: 44)
            }
            .overlay {
                HStack(spacing: 8) {
                    AgentIcon(
                        character: workspace.avatar(of: agent), awake: !agent.state.isAsleep, size: 30)
                    Text(agent.name).font(.headline).lineLimit(1)
                }
                .padding(.horizontal, 56)
                .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 8)
            Picker("Show", selection: Binding(get: { page }, set: setPage)) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.bottom, 4)
            if page == .library {
                LibraryList(workspace: workspace, agent: agent).id(agent.id)
            } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !threads.looseApprovals.isEmpty {
                        Button(action: showApprovals) {
                            HStack(spacing: 12) {
                                ThreadGlyph(.approval)
                                Text(
                                    threads.looseApprovals.count == 1
                                        ? threads.looseApprovals[0].headline
                                        : "\(threads.looseApprovals.count) decisions wait on you"
                                )
                                .font(.callout.weight(.medium))
                                .lineLimit(2)
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(14)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 8)
                    }
                    ForEach(AgentThreads.Status.allCases, id: \.self) { status in
                        let rows = threads.rows(status)
                        if !rows.isEmpty {
                            Button {
                                withAnimation(.snappy(duration: 0.25)) { toggle(status) }
                            } label: {
                                HStack(spacing: 6) {
                                    Text(status.rawValue).foregroundStyle(.secondary)
                                    Text("\(rows.count)").foregroundStyle(.tertiary)
                                    Spacer()
                                    Image(systemName: "chevron.down")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.tertiary)
                                        .rotationEffect(.degrees(collapsed.contains(status) ? -90 : 0))
                                }
                                .font(.subheadline)
                                .padding(.horizontal, 12)
                                .padding(.top, 18)
                                .padding(.bottom, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(.isHeader)
                            if !collapsed.contains(status) {
                                ForEach(rows) { row in
                                    Button { open(row.item) } label: { ThreadRow(row: row) }
                                        .buttonStyle(RowButtonStyle(selected: row.item.sessionId == current))
                                }
                            }
                        }
                    }
                    if threads.groups.values.allSatisfy(\.isEmpty) && threads.looseApprovals.isEmpty {
                        ContentUnavailableView(
                            "No threads yet", systemImage: "bubble.left.and.bubble.right",
                            description: Text("Start one below.")
                        )
                        .padding(.top, 80)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 96)
            }
            .refreshable { await workspace.refresh() }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            HStack {
                Spacer()
                NewThreadPill(action: newThread)
            }
            .padding(.horizontal, 16)
            .padding(.top, 28)
            .padding(.bottom, 8)
            .background { BottomFade() }
        }
        .background(Theme.sidebar.ignoresSafeArea())
    }

    private func toggle(_ status: AgentThreads.Status) {
        if collapsed.contains(status) { collapsed.remove(status) } else { collapsed.insert(status) }
    }
}

struct ThreadRow: View {
    let row: AgentThreads.Row

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ThreadGlyph(row: row)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(row.title)
                        .font(.callout.weight(row.item.isUnread || row.status == .waiting ? .semibold : .regular))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(Self.age(row.item.lastActivity))
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                }
                if let subtitle = row.subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .padding(.vertical, 1)
    }

    /// How long ago, in the fewest characters: now, 5m, 3h, 2d, 6w, 4mo.
    static func age(_ date: Date, now: Date = Date()) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        switch minutes {
        case ..<1: return "now"
        case ..<60: return "\(minutes)m"
        case ..<(60 * 24): return "\(minutes / 60)h"
        case ..<(60 * 24 * 14): return "\(minutes / (60 * 24))d"
        case ..<(60 * 24 * 60): return "\(minutes / (60 * 24 * 7))w"
        default: return "\(minutes / (60 * 24 * 30))mo"
        }
    }
}
