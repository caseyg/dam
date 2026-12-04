import PlatformAppCore
import PlatformKit
import SwiftUI

/// Where the owner picks the character an Agent is drawn as, from the ones
/// the web offers them. The pick is saved as the web saves it, so the Agent
/// has the same face everywhere.
struct AvatarPicker: View {
    let workspace: Workspace
    let agent: Agent

    @Environment(\.dismiss) private var dismiss
    @State private var picked: AvatarCharacter
    /// The characters the owner unlocked; nil until known, and then every
    /// character is offered, as on the web.
    @State private var unlocked: [AvatarCharacter]?
    @State private var saving = false
    @State private var failure: String?

    private let current: AvatarCharacter

    init(workspace: Workspace, agent: Agent) {
        self.workspace = workspace
        self.agent = agent
        current = workspace.avatar(of: agent)
        _picked = State(initialValue: current)
    }

    private var offered: [AvatarCharacter] {
        AvatarCharacter.offered(unlocked: unlocked, current: current)
    }

    private var locked: Int { AvatarCharacter.allCases.count - offered.count }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                        ForEach(offered, id: \.self) { character in
                            cell(character)
                        }
                        ForEach(0..<locked, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(
                                    Color.primary.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                                )
                                .aspectRatio(1, contentMode: .fit)
                                .overlay {
                                    Image(systemName: "lock").font(.footnote).foregroundStyle(.tertiary)
                                }
                                .accessibilityLabel("Locked icon")
                        }
                    }
                    if locked > 0 {
                        Text("Unlock the rest on the Get started checklist on the web.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .animation(.smooth(duration: 0.2), value: offered)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Theme.canvas.ignoresSafeArea())
            .navigationTitle("Agent icon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Done", systemImage: "checkmark") { save() }
                    }
                }
            }
        }
        .tint(Theme.tint)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .task { unlocked = try? await workspace.api.unlockedAvatars() }
        .alert(
            "Could not change the icon",
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func cell(_ character: AvatarCharacter) -> some View {
        let chosen = character == picked
        return Button {
            withAnimation(.snappy(duration: 0.2)) { picked = character }
        } label: {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(chosen ? Theme.tint.opacity(0.1) : Theme.surface)
                .aspectRatio(1, contentMode: .fit)
                .overlay { AgentIcon(character: character, size: 40) }
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Theme.tint, lineWidth: chosen ? 2 : 0)
                }
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: chosen)
        .accessibilityLabel(character.rawValue.capitalized)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func save() {
        guard picked != current else { return dismiss() }
        saving = true
        Task {
            failure = await workspace.setAvatar(agent, to: picked)
            saving = false
            if failure == nil { dismiss() }
        }
    }
}
