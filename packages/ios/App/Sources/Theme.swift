import PlatformAppCore
import PlatformKit
import SwiftUI
import UIKit

/// The app's surfaces: warm neutrals in both appearances, so panels read as
/// paper and ink instead of the system's cool grays.
enum Theme {
    /// The conversation's background.
    static let canvas = dynamic(light: 0xFAF9F5, dark: 0x262624)
    /// The drawers' background, a step behind the conversation.
    static let sidebar = dynamic(light: 0xF2F0E9, dark: 0x1F1E1D)
    /// Cards, bubbles and fields on either background.
    static let surface = dynamic(light: 0xEDEAE1, dark: 0x30302E)
    /// The fill of a selected or pressed row.
    static let selection = Color.primary.opacity(0.08)
    static let tint = dynamic(light: 0x3B6FD4, dark: 0x7FA7F5)
    static let attention = dynamic(light: 0xC2681C, dark: 0xE8A259)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

extension UIColor {
    fileprivate convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension View {
    /// Liquid Glass where the system has it, a thin material before that.
    @ViewBuilder func glass<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

/// A round glass button holding one symbol: every header button in the app.
struct GlassCircleButton: View {
    let systemImage: String
    let label: String
    var badge: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .glass(in: Circle())
                .overlay(alignment: .topTrailing) {
                    if let badge { Circle().fill(badge).frame(width: 9, height: 9).offset(x: -2, y: 2) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// The pill that starts a thread, at the bottom of each drawer.
struct NewThreadPill: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("New thread", systemImage: "plus")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color(.systemBackground))
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
                .background(Color.primary, in: Capsule())
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
    }
}

/// A list row with no separator: a rounded fill when selected or pressed.
struct RowButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected || configuration.isPressed ? Theme.selection : Color.clear,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// An Agent's mark: its initial set in serif on a soft tile, the colour
/// picked from its id so it stays the same everywhere.
struct AgentIcon: View {
    let agent: Agent
    var size: CGFloat = 32

    private static let palette: [(UInt32, UInt32)] = [
        (0xD99A6C, 0xB8683F), (0x9DB08A, 0x6B8560), (0x8FA6C4, 0x5C779E), (0xB79AC0, 0x86689A),
        (0xD6B36A, 0xA98335), (0x7FB5AE, 0x4E8A84), (0xD79C9C, 0xAD6464), (0xA9A493, 0x7B7667),
    ]

    var body: some View {
        let index = agent.id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        let pair = Self.palette[index % Self.palette.count]
        let shape = RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
        Text(agent.name.first.map { String($0).uppercased() } ?? "?")
            .font(.system(size: size * 0.52, weight: .semibold, design: .serif))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(
                    colors: [Color(hex: pair.0), Color(hex: pair.1)],
                    startPoint: .topLeading, endPoint: .bottomTrailing),
                in: shape
            )
            .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

extension Color {
    fileprivate init(hex: UInt32) { self.init(uiColor: UIColor(hex: hex)) }
}

/// What a thread is doing, as one small mark in front of its title.
struct ThreadGlyph: View {
    enum Kind: Equatable { case approval, question, working, unread, pinned, quiet }

    let kind: Kind

    init(_ kind: Kind) { self.kind = kind }

    init(row: AgentThreads.Row) {
        switch row.status {
        case .waiting: kind = row.approvals.isEmpty ? .question : .approval
        case .working: kind = .working
        case .recent: kind = row.item.isUnread ? .unread : row.pinned ? .pinned : .quiet
        }
    }

    init(item: AttentionItem) {
        kind = item.working ? .working : item.isUnread ? .unread : .quiet
    }

    var body: some View {
        Group {
            switch kind {
            case .approval:
                Image(systemName: "hand.raised.fill").foregroundStyle(Theme.attention)
            case .question:
                Image(systemName: "questionmark.bubble.fill").foregroundStyle(Theme.attention)
            case .working:
                Spinner()
            case .unread:
                Circle().fill(Theme.tint).frame(width: 9, height: 9)
            case .pinned:
                Image(systemName: "pin.fill").foregroundStyle(.secondary)
            case .quiet:
                Image(systemName: "bubble.left").foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 14, weight: .medium))
        .frame(width: 22, height: 22)
        .accessibilityLabel(label)
    }

    private var label: String {
        switch kind {
        case .approval: return "Needs your approval"
        case .question: return "Asked you a question"
        case .working: return "Working"
        case .unread: return "New reply"
        case .pinned: return "Pinned"
        case .quiet: return "Read"
        }
    }
}

/// A small arc that turns while a thread works.
struct Spinner: View {
    @State private var turning = false

    var body: some View {
        Circle()
            .trim(from: 0.1, to: 0.8)
            .stroke(Theme.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 13, height: 13)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
    }
}

/// Set while a sideways scroller inside the conversation, such as a code
/// block, is being dragged, so the drawers leave that drag alone.
@MainActor
enum DrawerLock {
    static var scrolling = 0
}

extension View {
    /// Marks a horizontal scroller whose drags must not move the drawers.
    @ViewBuilder func holdsDrawers() -> some View {
        if #available(iOS 18.0, *) {
            onScrollPhaseChange { old, new in
                if old == .idle, new != .idle { DrawerLock.scrolling += 1 }
                if old != .idle, new == .idle { DrawerLock.scrolling = max(0, DrawerLock.scrolling - 1) }
            }
        } else {
            self
        }
    }
}
