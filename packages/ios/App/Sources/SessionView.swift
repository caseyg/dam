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
    @State private var model: SessionModel
    @State private var network = NetworkWatch()
    @FocusState private var composing: Bool
    @Environment(\.scenePhase) private var scenePhase

    init(workspace: Workspace, route: SessionRoute) {
        self.route = route
        self.workspace = workspace
        _model = State(
            initialValue: SessionModel(
                workspace: workspace, agentId: route.agentId, sessionId: route.sessionId,
                title: route.title))
    }

    var body: some View {
        VStack(spacing: 0) {
            if let banner { StatusBanner(banner: banner) { model.retryNow() } }
            transcript
            Divider()
            if !model.transcript.queue.isEmpty { QueueStrip(model: model) }
            ForEach(model.permissions) { request in
                PermissionCard(request: request) { optionId in
                    Task { await model.answer(request, optionId: optionId) }
                }
            }
            Composer(model: model, composing: $composing)
        }
        .task { await model.open() }
        .onAppear { if route.sessionId == nil { composing = true } }
        .onDisappear { model.close() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { model.retryNow() } }
        .onChange(of: network.online) { _, online in if online { model.retryNow() } }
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

    @ViewBuilder private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(model.transcript.messages) { message in
                        bubble(message).id(message.id)
                    }
                    if model.isWorking { WorkingLine().id("working") }
                    approvals
                    Color.clear.frame(height: 1).id("end")
                }
                .padding()
            }
            .overlay { if model.transcript.isEmpty { emptyState } }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .onChange(of: model.transcript.messages.last?.parts.count) {
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: model.transcript.messages.count) {
                proxy.scrollTo("end", anchor: .bottom)
            }
        }
    }

    @ViewBuilder private func bubble(_ message: TranscriptMessage) -> some View {
        let pending = message.role == .user ? model.outboxItem(message.id) : nil
        MessageView(message: message, outbox: pending, connected: model.phase == .ready)
            .contentShape(Rectangle())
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
    }

    @ViewBuilder private var emptyState: some View {
        Group {
            if route.sessionId == nil {
                ContentUnavailableView(
                    "New thread", systemImage: "bubble.left.and.text.bubble.right",
                    description: Text("Write below. It's sent as soon as the agent is ready."))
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
            .padding(12)
            .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            .id("approval-\(approval.id)")
        }
    }
}

/// The connection's state in one line, above the conversation.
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
            Spacer()
            if banner.retry { Button("Retry", action: retry).fontWeight(.semibold) }
        }
        .font(.footnote)
        .padding(.horizontal)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .transition(.move(edge: .top).combined(with: .opacity))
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

private struct WorkingLine: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Working").font(.subheadline).foregroundStyle(.secondary)
        }
    }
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
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.thinMaterial)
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
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12))
    }
}

private struct Composer: View {
    @Bindable var model: SessionModel
    var composing: FocusState<Bool>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error = model.sendError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    model.isWorking ? "Queue a message" : "Message", text: $model.draft,
                    axis: .vertical
                )
                .lineLimit(1...6)
                .focused(composing)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))

                // While the agent works, Stop takes Send's place until there
                // is text to queue.
                if model.isWorking && !model.canSend {
                    Button {
                        Task { await model.stop() }
                    } label: {
                        Image(systemName: "stop.circle.fill").font(.title)
                    }
                    .tint(.red)
                    .accessibilityLabel("Stop")
                } else {
                    Button {
                        Task { await model.send() }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.title)
                    }
                    .disabled(!model.canSend)
                    .accessibilityLabel("Send")
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}
