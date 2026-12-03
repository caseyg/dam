import PlatformAppCore
import PlatformKit
import SwiftUI

struct SessionView: View {
    let route: SessionRoute
    @State private var model: SessionModel
    @FocusState private var composing: Bool

    init(workspace: Workspace, route: SessionRoute) {
        self.route = route
        _model = State(
            initialValue: SessionModel(
                workspace: workspace, agentId: route.agentId, sessionId: route.sessionId))
    }

    var body: some View {
        VStack(spacing: 0) {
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
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.open() }
        .onDisappear { model.close() }
    }

    @ViewBuilder private var transcript: some View {
        switch model.phase {
        case .idle, .connecting:
            ProgressView("Connecting").frame(maxHeight: .infinity)
        case .waking:
            ProgressView("Waking the agent").frame(maxHeight: .infinity)
        case .failed(let reason):
            ContentUnavailableView {
                Label("Could not open the session", systemImage: "wifi.exclamationmark")
            } description: {
                Text(reason)
            } actions: {
                Button("Retry") { Task { await model.open() } }
            }
            .frame(maxHeight: .infinity)
        case .ready:
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(model.transcript.messages) { message in
                            MessageView(message: message).id(message.id)
                        }
                        if model.isWorking { WorkingLine().id("working") }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding()
                }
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
    }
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
