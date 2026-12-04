import PlatformAppCore
import PlatformKit
import SwiftUI

struct MessageView: View, Equatable {
    let message: TranscriptMessage
    /// The outbox entry of a message written here and not yet delivered.
    var outbox: OutboxItem? = nil
    var connected = true

    /// The text put up to select a part of.
    @State private var selecting: SelectableText?
    /// Whether the turn's trace is up on its sheet.
    @State private var showingTrace = false

    nonisolated static func == (a: MessageView, b: MessageView) -> Bool {
        a.message == b.message && a.outbox == b.outbox && a.connected == b.connected
    }

    var body: some View {
        Group {
            switch message.role {
            case .user: userBubble
            case .assistant: reply
            }
        }
        .sheet(item: $selecting) { SelectTextView(text: $0.text) }
        // Built from the message, so the trace grows while the turn runs.
        .sheet(isPresented: $showingTrace) {
            TraceView(parts: message.trace, live: message.streaming)
        }
    }

    private var userBubble: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(message.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .opacity(message.unconfirmed || outbox != nil ? 0.6 : 1)
            if let status {
                Text(status).font(.caption2).foregroundStyle(failed ? Color.red : Color.secondary)
                    .contentTransition(.opacity)
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: status)
        .animation(.smooth(duration: 0.25), value: message.unconfirmed || outbox != nil)
        .padding(.leading, 48)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var failed: Bool { outbox?.state == .failed || message.error != nil }

    private var status: String? {
        if let outbox {
            switch outbox.state {
            case .waiting: return connected ? "Sending" : "Will send when connected"
            case .sending: return "Sending"
            case .queued: return "Queued"
            case .uncertain: return "Checking it arrived"
            case .failed:
                let reason = outbox.failure.map { ": \($0)" } ?? ""
                return "Not sent\(reason) · Tap to retry"
            }
        }
        if let error = message.error { return "Not sent: \(error)" }
        if message.unconfirmed { return "Sending" }
        if message.queued { return "Queued" }
        if message.steered { return "Sent into the running turn" }
        return nil
    }

    private var reply: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(message.segments) { segment in
                Group {
                    switch segment {
                    case .prose(_, let text):
                        // A reply is many parts; the menu belongs to the
                        // one piece of prose held.
                        MarkdownText(text: text)
                            .contentShape(
                                .contextMenuPreview, RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .contextMenu {
                                Button("Copy", systemImage: "doc.on.doc") {
                                    UIPasteboard.general.string = text
                                }
                                Button("Select text", systemImage: "selection.pin.in.out") {
                                    selecting = SelectableText(text: text)
                                }
                                ShareLink(item: text)
                            }
                    case .activity(let activity):
                        // The work between the prose is one line here and
                        // the whole trace on a sheet.
                        ActivityRow(activity: activity) { showingTrace = true }
                    }
                }
                .transition(.opacity)
            }
            if message.stopped {
                Label("Stopped", systemImage: "stop.circle").font(.caption).foregroundStyle(.secondary)
            }
            if let error = message.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.smooth(duration: 0.2), value: message.segments.count)
    }
}

/// Markdown as the reply streams: prose keeps inline styling, and fenced
/// code goes into its own scrolling block. An unclosed fence at the end of a
/// streaming reply is drawn as code.
struct MarkdownText: View, Equatable {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.parsed(text).enumerated()), id: \.offset) { _, block in
                if block.isCode {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(block.text).font(.callout.monospaced())
                    }
                    .holdsDrawers()
                    .padding(12)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contextMenu {
                        Button("Copy code", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = block.text
                        }
                    }
                } else {
                    // Not selectable in place: a selectable text takes the
                    // taps meant for its links. The menu offers selection.
                    Text(block.styled)
                }
            }
        }
    }

    /// A block ready to draw.
    final class Block {
        let text: String
        let isCode: Bool
        let styled: AttributedString

        init(text: String, isCode: Bool) {
            self.text = text
            self.isCode = isCode
            styled = isCode ? AttributedString() : MarkdownText.inline(text)
        }
    }

    private final class Parsed {
        let blocks: [Block]
        init(_ blocks: [Block]) { self.blocks = blocks }
    }

    private static let cache: NSCache<NSString, Parsed> = {
        let cache = NSCache<NSString, Parsed>()
        cache.countLimit = 400
        return cache
    }()

    /// The text's blocks, parsed once: a reply is drawn many times while
    /// the one after it streams, and parsing markdown is the slow part.
    static func parsed(_ text: String) -> [Block] {
        if let known = cache.object(forKey: text as NSString) { return known.blocks }
        let made = blocks(text).map { Block(text: $0.text, isCode: $0.isCode) }
        cache.setObject(Parsed(made), forKey: text as NSString)
        return made
    }

    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    static func blocks(_ text: String) -> [(text: String, isCode: Bool)] {
        var blocks: [(String, Bool)] = []
        var current: [Substring] = []
        var inCode = false
        func flush() {
            let joined = current.joined(separator: "\n")
            let trimmed = inCode ? joined : joined.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { blocks.append((trimmed, inCode)) }
            current = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                flush()
                inCode.toggle()
            } else {
                current.append(line)
            }
        }
        flush()
        return blocks.map { (text: $0.0, isCode: $0.1) }
    }
}

struct SelectableText: Identifiable {
    let id = UUID()
    let text: String
}

/// A message's text on a sheet, where any part of it can be selected.
struct SelectTextView: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CodeTextView(text: .constant(text), editable: false, monospaced: false)
                .background(Theme.canvas.ignoresSafeArea())
                .navigationTitle("Select text")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A tool call in the trace: one line until opened, then what went in and
/// what came out.
struct ToolCallView: View {
    let call: ToolCall
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { open.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Group {
                        if call.isRunning {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: call.failed ? "xmark.circle" : icon)
                                .foregroundStyle(call.failed ? .red : .secondary)
                        }
                    }
                    .frame(width: 18)
                    Text(call.title.isEmpty ? "Tool" : call.title)
                        .font(.subheadline)
                        .lineLimit(open ? 3 : 1)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    if !fields.isEmpty {
                        block("Input") {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(fields, id: \.name) { field in
                                    VStack(alignment: .leading, spacing: 2) {
                                        if field.name != "command" {
                                            Text(field.name.capitalized)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.secondary)
                                        }
                                        Text(field.value).font(.caption.monospaced())
                                    }
                                }
                            }
                        }
                    }
                    ForEach(Array(call.diffs.enumerated()), id: \.offset) { _, diff in
                        block("Edit") { DiffView(diff: diff) }
                    }
                    if !call.output.isEmpty {
                        block("Output") {
                            ScrollView(.horizontal, showsIndicators: false) {
                                Text(call.output.suffix(4000)).font(.caption.monospaced())
                            }
                        }
                    }
                }
                .padding(.leading, 28)
                .transition(.opacity)
            }
        }
    }

    /// The call's input as named lines, the command first.
    private var fields: [(name: String, value: String)] {
        guard case .object(let object)? = call.input else { return [] }
        return object.keys.sorted { $0 == "command" || ($1 != "command" && $0 < $1) }.compactMap { key in
            switch object[key] {
            case .string(let text)?: return text.isEmpty ? nil : (key, String(text.prefix(2000)))
            case .int(let number)?: return (key, String(number))
            case .double(let number)?: return (key, String(number))
            case .bool(let flag)?: return (key, flag ? "true" : "false")
            default: return nil
            }
        }
    }

    private func block<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string =
                            title == "Output"
                            ? call.output : fields.map(\.value).joined(separator: "\n")
                    }
                }
        }
    }

    private var icon: String {
        switch call.kind {
        case "read": return "doc.text"
        case "edit": return "pencil"
        case "delete": return "trash"
        case "search": return "magnifyingglass"
        case "execute": return "terminal"
        case "fetch": return "globe"
        case "think": return "brain"
        default: return "wrench.and.screwdriver"
        }
    }
}

/// A file edit as removed and added lines. It shows the lines that differ at
/// the start and end trimmed away, not a full line-by-line alignment.
private struct DiffView: View {
    let diff: ToolCall.Diff

    var body: some View {
        let (removed, added) = Self.changed(old: diff.oldText ?? "", new: diff.newText)
        VStack(alignment: .leading, spacing: 2) {
            Text(diff.path).font(.caption.weight(.semibold))
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(removed.prefix(40).enumerated()), id: \.offset) { _, line in
                        Text("- " + line).foregroundStyle(.red)
                    }
                    ForEach(Array(added.prefix(40).enumerated()), id: \.offset) { _, line in
                        Text("+ " + line).foregroundStyle(.green)
                    }
                }
                .font(.caption.monospaced())
            }
        }
    }

    static func changed(old: String, new: String) -> (removed: [Substring], added: [Substring]) {
        var a = old.split(separator: "\n", omittingEmptySubsequences: false)[...]
        var b = new.split(separator: "\n", omittingEmptySubsequences: false)[...]
        while let x = a.first, let y = b.first, x == y {
            a = a.dropFirst()
            b = b.dropFirst()
        }
        while let x = a.last, let y = b.last, x == y {
            a = a.dropLast()
            b = b.dropLast()
        }
        return (Array(a), Array(b))
    }
}

struct PlanView: View {
    let entries: [PlanEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: icon(entry.status)).foregroundStyle(.secondary)
                    Text(entry.content)
                        .strikethrough(entry.status == "completed")
                        .foregroundStyle(entry.status == "completed" ? .secondary : .primary)
                }
                .font(.subheadline)
            }
        }
    }

    private func icon(_ status: String) -> String {
        switch status {
        case "completed": return "checkmark.circle.fill"
        case "in_progress": return "circle.dotted"
        default: return "circle"
        }
    }
}
