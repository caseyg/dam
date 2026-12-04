import PlatformAppCore
import PlatformKit
import SwiftUI

/// Everything that waits on the owner's decision, answerable in place.
struct ApprovalsView: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(workspace.liveApprovals) { approval in
                    ApprovalCard(
                        approval: approval,
                        agentName: workspace.agent(approval.agentId)?.name ?? "Agent"
                    ) { action in
                        await workspace.answer(approval, with: action)
                    }
                }
                if workspace.liveApprovals.isEmpty {
                    ContentUnavailableView(
                        "Nothing waits on you", systemImage: "checkmark.circle")
                }
            }
            .navigationTitle("Approvals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .refreshable { await workspace.refresh() }
        }
    }
}

struct ApprovalCard: View {
    let approval: Approval
    let agentName: String
    let answer: (ApprovalAction) async -> Void

    @State private var confirming: ApprovalAction?
    @State private var answering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(agentName).font(.caption).foregroundStyle(.secondary)
            Text(approval.headline).font(.headline)
            if let detail = approval.detail, !detail.isEmpty {
                Text(detail).font(.callout.monospaced()).lineLimit(6)
            }
            if let arguments = approval.arguments {
                DisclosureGroup("Arguments") {
                    Text(arguments.jsonString(pretty: true))
                        .font(.caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption)
            }
            HStack {
                ForEach(approval.actions.filter { $0 == .allowOnce || $0 == .deny }, id: \.self) {
                    action in
                    Button(action.label, role: action.isDestructive ? .destructive : nil) {
                        run(action)
                    }
                    .buttonStyle(.bordered)
                    .tint(action.isDestructive ? .red : nil)
                }
                let standing = approval.actions.filter { $0 == .allowAlways || $0 == .denyAlways }
                if approval.actions == [.allowAlways, .deny], let allow = standing.first {
                    Button(allow.label) { run(allow) }.buttonStyle(.bordered)
                } else if !standing.isEmpty {
                    Menu {
                        ForEach(standing, id: \.self) { action in
                            Button(action.label, role: action.isDestructive ? .destructive : nil) {
                                run(action)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                Spacer()
                if answering { ProgressView() }
            }
            .disabled(answering)
        }
        .padding(.vertical, 4)
        .confirmationDialog(
            "This writes a standing network rule and restarts the agent.",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let action = confirming {
                Button("\(action.label) and restart", role: action.isDestructive ? .destructive : nil) {
                    perform(action)
                }
            }
        }
    }

    private func run(_ action: ApprovalAction) {
        if action.needsConfirmation(for: approval) {
            confirming = action
        } else {
            perform(action)
        }
    }

    private func perform(_ action: ApprovalAction) {
        answering = true
        Task {
            await answer(action)
            answering = false
        }
    }
}
