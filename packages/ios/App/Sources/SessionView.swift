import Network
import PlatformAppCore
import PlatformKit
import SwiftUI

/// A thread to show: an existing one, or a new chat on an Agent.
struct SessionRoute: Hashable {
    let agentId: String
    let sessionId: String?
    let title: String
}

/// One thread. It never blocks on the network: the saved messages show at
/// once, a slim banner says how the connection is doing, and the composer
/// takes messages from the first frame.
struct SessionView: View {
    let route: SessionRoute
    let workspace: Workspace
    /// A message this new thread starts by sending, and the note that it went.
    var firstMessage: String? = nil
    var firstMessageSent: () -> Void = {}
    /// Starts another thread with the text, instead of sending it here.
    var sendAsNewThread: ((String) -> Void)? = nil
    @State private var model: SessionModel
    @State private var network = NetworkWatch()
    /// The banner on screen, which trails `banner` so a quick connection
    /// never flashes one.
    @State private var shownBanner: StatusBanner.Banner?
    /// How many of the newest messages are drawn.
    @State private var window = SessionView.page
    /// A link from the conversation, open in the in-app browser.
    @State private var page: LibraryList.WebPage?
    @FocusState private var composing: Bool
    @Environment(\.scenePhase) private var scenePhase

    init(
        workspace: Workspace, route: SessionRoute, firstMessage: String? = nil,
        firstMessageSent: @escaping () -> Void = {}, sendAsNewThread: ((String) -> Void)? = nil
    ) {
        self.route = route
        self.workspace = workspace
        self.firstMessage = firstMessage
        self.firstMessageSent = firstMessageSent
        self.sendAsNewThread = sendAsNewThread
        _model = State(
            initialValue: SessionModel(
                workspace: workspace, agentId: route.agentId, sessionId: route.sessionId,
                title: route.title))
    }

    private static let page = 40

    var body: some View {
        VStack(spacing: 0) {
            transcript
                .overlay(alignment: .top) {
                    if let shownBanner {
                        StatusBanner(banner: shownBanner) { model.retryNow() }
                    }
                }
            if !model.transcript.queue.isEmpty { QueueStrip(model: model) }
            ForEach(model.permissions) { request in
                PermissionCard(request: request) { optionId in
                    Task { await model.answer(request, optionId: optionId) }
                }
            }
            Composer(model: model, composing: $composing, sendAsNewThread: newThreadAction)
        }
        // The header, which is not this view's, shows the thread's todos.
        .preference(key: ThreadPlanKey.self, value: model.transcript.plan)
        .task {
            // The outbox holds the message until the new thread is connected.
            if let firstMessage {
                firstMessageSent()
                model.draft = firstMessage
                await model.send()
            }
            await model.open()
        }
        .task(id: banner) {
            // Connecting usually takes a moment: say so only when it drags.
            if banner?.busy == true, shownBanner == nil {
                try? await Task.sleep(for: .milliseconds(700))
                if Task.isCancelled { return }
            }
            withAnimation(.smooth(duration: 0.25)) { shownBanner = banner }
        }
        // A new thread opens ready to type, and one started by sending keeps
        // the keyboard the message was typed on.
        .onAppear { if route.sessionId == nil { composing = true } }
        .onDisappear { model.close() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { model.retryNow() } }
        .onChange(of: network.online) { _, online in if online { model.retryNow() } }
    }

    /// Nothing to split off from a thread that has not started.
    private var newThreadAction: ((String) -> Void)? {
        route.sessionId == nil && model.transcript.isEmpty ? nil : sendAsNewThread
    }

    private var banner: StatusBanner.Banner? {
        let saved = !model.transcript.isEmpty
        switch model.phase {
        case .idle, .connecting: return .init(text: "Connecting…", busy: true)
        case .waking: return .init(text: "Waking the agent…", busy: true)
        case .offline:
            return .init(
                text: saved ? "Offline · showing saved messages" : "Can't reach the agent",
                busy: false, retry: true)
        case .ready: return model.showingSaved ? .init(text: "Updating…", busy: true) : nil
        }
    }

    /// The messages drawn: the newest, less the reply that has nothing in
    /// it yet, which would be an empty row.
    private var visible: ArraySlice<TranscriptMessage> {
        model.transcript.messages.suffix(window)
    }

    /// The conversation. Its rows are a plain stack, not a lazy one: the
    /// newest few dozen messages are cheap to lay out, and a lazy stack
    /// pinned to the bottom loses its place when a row of no height joins.
    @ViewBuilder private var transcript: some View {
        let count = model.transcript.messages.count
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if count > window {
                        Button("Show earlier messages") { window += Self.page }
                            .font(.footnote.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    ForEach(visible) { message in
                        if message.role == .user || !message.parts.isEmpty || message.error != nil
                            || message.stopped
                        {
                            bubble(message).id(message.id)
                                .transition(.opacity.combined(with: .offset(y: 6)))
                        }
                    }
                    // A reply that ends in work already says so itself.
                    if model.isWorking, model.transcript.messages.last?.endsInLiveActivity != true {
                        WorkingLine().id("working").transition(.opacity)
                    }
                    approvals
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .animation(.smooth(duration: 0.25), value: count)
                .animation(.smooth(duration: 0.25), value: model.isWorking)
            }
            .overlay { if model.transcript.isEmpty { emptyState.transition(.opacity) } }
            .animation(.smooth(duration: 0.2), value: model.transcript.isEmpty)
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            // Links open over the conversation, as artifacts do from the
            // Library. An address with no host is one on this install.
            .environment(
                \.openURL,
                OpenURLAction { url in
                    let resolved = url.scheme == nil
                        ? URL(string: url.absoluteString, relativeTo: workspace.host.baseURL)?.absoluteURL
                        : url
                    guard let resolved, let scheme = resolved.scheme?.lowercased(),
                        scheme == "http" || scheme == "https"
                    else { return .systemAction }
                    page = LibraryList.WebPage(url: resolved)
                    return .handled
                }
            )
            .fullScreenCover(item: $page) { SafariView(url: $0.url).ignoresSafeArea() }
            // The view follows new output by its bottom anchor. Only the
            // person's own message moves it, from wherever they had read to.
            .onChange(of: model.transcript.messages.last { $0.role == .user }?.id) {
                withAnimation(.smooth(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private func bubble(_ message: TranscriptMessage) -> some View {
        if message.role == .user {
            let pending = model.outboxItem(message.id)
            MessageView(message: message, outbox: pending, connected: model.phase == .ready)
                .equatable()
                .onTapGesture { if pending?.state == .failed { model.retry(message.id) } }
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
                    if pending?.state == .failed {
                        Button("Retry", systemImage: "arrow.clockwise") { model.retry(message.id) }
                    }
                    if pending?.state == .failed || pending?.state == .waiting {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            model.discard(message.id)
                        }
                    }
                }
        } else {
            // A reply carries its own menus, one per piece of prose, and no
            // tap of its own, which would take the taps meant for its links.
            MessageView(message: message, connected: model.phase == .ready).equatable()
        }
    }

    @ViewBuilder private var emptyState: some View {
        Group {
            if route.sessionId == nil {
                // A thread started by sending has its message on the way.
                if firstMessage == nil {
                ContentUnavailableView(
                    "New thread", systemImage: "bubble.left.and.text.bubble.right",
                    description: Text("Write below. It's sent as soon as the agent is ready."))
                }
            } else if model.phase != .ready {
                Text("Loading messages…").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .allowsHitTesting(false)
    }

    /// The approvals this thread waits on, answerable here, after its
    /// last message so they scroll with the conversation.
    @ViewBuilder private var approvals: some View {
        let pending = route.sessionId.map {
            workspace.threads(agentId: route.agentId).approvals(sessionId: $0)
        } ?? []
        ForEach(pending) { approval in
            ApprovalCard(approval: approval, agentName: "Waiting on you") { action in
                await workspace.answer(approval, with: action)
            }
            .padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .id("approval-\(approval.id)")
        }
    }
}

/// The connection's state in one line, floating over the conversation so
/// that it comes and goes without moving a message.
struct StatusBanner: View {
    struct Banner: Equatable {
        var text: String
        var busy: Bool
        var retry = false
    }

    let banner: Banner
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if banner.busy {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "wifi.slash").foregroundStyle(.secondary)
            }
            Text(banner.text).foregroundStyle(.secondary)
            if banner.retry { Button("Retry", action: retry).fontWeight(.semibold) }
        }
        .font(.footnote)
        .padding(.horizontal, 14)
        .frame(height: 32)
        .glass(in: Capsule())
        .padding(.top, 6)
        .transition(.opacity.combined(with: .scale(scale: 0.94)))
    }
}

/// Whether the device has a network path, to retry the moment it returns.
@Observable
final class NetworkWatch {
    var online = true
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            DispatchQueue.main.async { self?.online = online }
        }
        monitor.start(queue: DispatchQueue(label: "network-watch"))
    }

    deinit { monitor.cancel() }
}

/// The prompts waiting behind the running turn. Each can go back to the
/// composer, or into the running turn now.
private struct QueueStrip: View {
    let model: SessionModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(model.transcript.queue) { queued in
                HStack(spacing: 8) {
                    Image(systemName: queued.steering ? "arrow.turn.down.right" : "clock")
                        .foregroundStyle(.secondary)
                    Text(queued.text).font(.subheadline).lineLimit(1)
                    Spacer()
                    if queued.editable && !queued.steering {
                        Button("Send now") { Task { await model.sendNow(queued) } }
                            .font(.caption)
                        Button {
                            Task { await model.takeBack(queued) }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Take back")
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }
}

private struct PermissionCard: View {
    let request: PermissionRequest
    let answer: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(request.title, systemImage: "hand.raised.fill").font(.subheadline.weight(.semibold))
            if let input = request.rawInput, !input.isNull {
                Text(input["command"]?.stringValue ?? input.jsonString(pretty: true))
                    .font(.caption.monospaced())
                    .lineLimit(8)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(request.options) { option in
                        Button(option.name, role: option.isAllow ? nil : .destructive) {
                            answer(option.optionId)
                        }
                        .buttonStyle(.bordered)
                        .tint(option.isAllow ? nil : .red)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}

private struct Composer: View {
    @Bindable var model: SessionModel
    var composing: FocusState<Bool>.Binding
    /// Offered on a long press of Send, when another thread can be started.
    var sendAsNewThread: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error = model.sendError {
                Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal, 8)
            }
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    TextField(
                        model.isWorking ? "Queue a message" : "Message", text: $model.draft,
                        axis: .vertical
                    )
                    .lineLimit(1...6)
                    .focused(composing)
                    .padding(.leading, 16)
                    .padding(.vertical, 13)
                    if let menu = model.modelMenu {
                        ModelMenuButton(menu: menu) { pair in
                            Task { await model.choose(pair) }
                        }
                        .padding(.leading, 16)
                        .padding(.bottom, 11)
                        .transition(.opacity)
                    }
                }
                .animation(.smooth(duration: 0.2), value: model.modelMenu == nil)

                // While the agent works, Stop takes Send's place until there
                // is text to queue.
                Group {
                    if model.isWorking && !model.canSend {
                        Button {
                            Task { await model.stop() }
                        } label: {
                            ComposerMark(systemImage: "stop.fill", enabled: true)
                        }
                        .accessibilityLabel("Stop")
                    } else if let sendAsNewThread {
                        // A tap sends; holding offers the other place to send.
                        Menu {
                            Button("Send here", systemImage: "arrow.up") { send() }
                            Button("New thread", systemImage: "plus.bubble") {
                                let text = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                                model.draft = ""
                                sendAsNewThread(text)
                            }
                        } label: {
                            ComposerMark(systemImage: "arrow.up", enabled: model.canSend)
                        } primaryAction: {
                            send()
                        }
                        .disabled(!model.canSend)
                        .accessibilityLabel("Send")
                        .accessibilityHint("Hold to send as a new thread")
                    } else {
                        Button(action: send) {
                            ComposerMark(systemImage: "arrow.up", enabled: model.canSend)
                        }
                        .disabled(!model.canSend)
                        .accessibilityLabel("Send")
                    }
                }
                .buttonStyle(.plain)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
                .padding(6)
                .animation(.snappy(duration: 0.2), value: model.isWorking && !model.canSend)
            }
            .glass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private func send() {
        Task { await model.send() }
    }
}

/// The model the Agent's chats run on, under the message. One menu, with a
/// submenu each for the model, the provider and the harness's own settings.
private struct ModelMenuButton: View {
    let menu: ModelMenu
    let choose: (SessionPair) -> Void

    var body: some View {
        Menu {
            Menu {
                Picker("Model", selection: modelPick) {
                    ForEach(menu.models) { Text(ModelMenu.label($0)).tag($0.name) }
                }
            } label: {
                Text("Model")
                Text(menu.model.map { ModelMenu.label($0) } ?? "Choose")
            }
            if menu.providers.count > 1 {
                Menu {
                    Picker("Provider", selection: providerPick) {
                        ForEach(menu.providers) { Text($0.displayName).tag($0.connectionId) }
                    }
                } label: {
                    Text("Provider")
                    Text(menu.provider?.displayName ?? "")
                }
            }
            ForEach(menu.settings) { option in
                Menu {
                    Picker(option.name, selection: pick(option)) {
                        ForEach(option.choices, id: \.value) { Text($0.name).tag($0.value) }
                    }
                } label: {
                    Text(option.name)
                    Text(option.choices.first { $0.value == menu.value(of: option) }?.name ?? "")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(menu.title).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .tint(.secondary)
        .sensoryFeedback(.selection, trigger: menu.pair)
        .accessibilityLabel("Model, \(menu.title)")
    }

    private var modelPick: Binding<String> {
        Binding(
            get: { menu.model?.name ?? "" },
            set: { name in
                if let model = menu.models.first(where: { $0.name == name }) { choose(menu.picking(model: model)) }
            })
    }

    private var providerPick: Binding<String> {
        Binding(
            get: { menu.provider?.connectionId ?? "" },
            set: { id in
                if let provider = menu.providers.first(where: { $0.connectionId == id }) {
                    choose(menu.picking(provider: provider))
                }
            })
    }

    private func pick(_ option: ModelCatalog.Option) -> Binding<String> {
        Binding(get: { menu.value(of: option) ?? "" }, set: { choose(menu.picking($0, for: option)) })
    }
}

/// The round mark at the end of the composer.
private struct ComposerMark: View {
    let systemImage: String
    let enabled: Bool

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(Color(.systemBackground))
            .frame(width: 34, height: 34)
            .background(Color.primary.opacity(enabled ? 1 : 0.2), in: Circle())
            .contentShape(Circle())
            .animation(.easeOut(duration: 0.15), value: enabled)
    }
}
