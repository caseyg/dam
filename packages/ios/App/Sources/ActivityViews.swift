import PlatformAppCore
import PlatformKit
import SwiftUI

/// A run of the Agent's work as one line of the conversation: what it is
/// doing now while it works, what it did afterwards. The whole trace opens
/// on a sheet.
struct ActivityRow: View {
    let activity: Activity
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 7) {
                Image(systemName: "sparkle")
                    .font(.footnote.weight(.semibold))
                    .symbolEffect(.pulse, isActive: activity.live)
                Text(activity.summary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .shimmer(activity.live)
                    .contentTransition(.opacity)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
            .animation(.smooth(duration: 0.2), value: activity.summary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(activity.live ? "Working: \(activity.summary)" : activity.summary)
        .accessibilityHint("Shows what the agent did")
    }
}

/// The line under the conversation while a turn runs with nothing to show
/// for it yet.
struct WorkingLine: View {
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "sparkle")
                .font(.footnote.weight(.semibold))
                .symbolEffect(.pulse, isActive: true)
            Text("Working…").shimmer(true)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(minHeight: 28)
    }
}

/// Everything the Agent did in a turn, in order.
struct TraceView: View {
    let parts: [TranscriptPart]
    let live: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(parts) { part in
                        switch part {
                        case .thought(_, let text):
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Circle().fill(.tertiary).frame(width: 5, height: 5)
                                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                                Text(MarkdownText.inline(text))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineSpacing(2)
                            }
                        case .tool(let call): ToolCallView(call: call)
                        case .plan(_, let entries):
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Updated todos", systemImage: "checklist")
                                    .font(.subheadline)
                                PlanView(entries: entries).padding(.leading, 26)
                            }
                        case .text: EmptyView()
                        }
                    }
                    if live {
                        Text("Thinking…").font(.callout).foregroundStyle(.secondary).shimmer(true)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.smooth(duration: 0.2), value: parts.count)
            }
            .background(Theme.canvas.ignoresSafeArea())
            .navigationTitle("Summary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// A band of light passing over text that stands for work in progress.
private struct Shimmer: ViewModifier {
    let active: Bool
    @State private var phase: CGFloat = -0.4
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if active && !reduceMotion {
            content
                .overlay {
                    content
                        .foregroundStyle(.primary)
                        .mask {
                            GeometryReader { proxy in
                                LinearGradient(
                                    colors: [.clear, .white, .clear], startPoint: .leading, endPoint: .trailing
                                )
                                .frame(width: max(60, proxy.size.width * 0.35))
                                .offset(x: phase * proxy.size.width)
                            }
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .onAppear {
                    withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) { phase = 1.1 }
                }
        } else {
            content
        }
    }
}

extension View {
    func shimmer(_ active: Bool) -> some View { modifier(Shimmer(active: active)) }
}

// MARK: - Todos

/// The open thread's todos, handed up to the header that shows them.
struct ThreadPlanKey: PreferenceKey {
    static let defaultValue: [PlanEntry] = []
    static func reduce(value: inout [PlanEntry], nextValue: () -> [PlanEntry]) {
        let next = nextValue()
        if !next.isEmpty { value = next }
    }
}

/// How far a thread's todos are, as a ring.
struct TodoRing: View {
    let entries: [PlanEntry]
    var size: CGFloat = 14

    var body: some View {
        let done = entries.done
        if done == entries.count {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: size))
                .foregroundStyle(Theme.tint)
        } else {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.18), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: CGFloat(done) / CGFloat(max(entries.count, 1)))
                    .stroke(Theme.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: size - 2, height: size - 2)
            .padding(1)
        }
    }
}

/// The thread's todos, opened from the header and laid over the top of the
/// conversation.
struct TodosCard<MenuItems: View>: View {
    let title: String
    let entries: [PlanEntry]
    @ViewBuilder let menu: MenuItems
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                TodoRing(entries: entries, size: 16)
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(entries.done)/\(entries.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Menu {
                    menu
                } label: {
                    Image(systemName: "ellipsis").frame(width: 36, height: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("Agent menu")
                Button(action: close) {
                    Image(systemName: "xmark").frame(width: 36, height: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("Close todos")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(height: 48)
            Divider().opacity(0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            mark(entry.status)
                                .frame(width: 18)
                                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                            Text(entry.content)
                                .font(.subheadline)
                                .foregroundStyle(entry.status == "pending" ? .secondary : .primary)
                                .opacity(entry.status == "completed" ? 0.55 : 1)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 340)
            .fixedSize(horizontal: false, vertical: true)
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
    }

    @ViewBuilder private func mark(_ status: String) -> some View {
        switch status {
        case "completed":
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.tint)
                .accessibilityLabel("Done")
        case "in_progress":
            ProgressView().controlSize(.mini).accessibilityLabel("In progress")
        default:
            Image(systemName: "circle").foregroundStyle(.tertiary).accessibilityLabel("To do")
        }
    }
}
