import PlatformAppCore
import PlatformKit
import SwiftUI
import UIKit

/// One file of an Agent's home: read as a document when it is markdown, as
/// source otherwise, and edited in place.
struct FileView: View {
    let api: PlatformAPI
    let agentId: String
    let path: String

    @Environment(\.dismiss) private var dismiss
    @State private var file: AgentFile?
    @State private var blocks: [MarkdownBlock] = []
    @State private var failure: String?
    @State private var showsSource = false
    /// The text being edited; nil while reading.
    @State private var draft: String?
    @State private var saving = false
    @State private var saveError: String?
    @State private var confirmingDiscard = false
    @State private var shared: URL?

    private var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    private var edited: Bool { draft != nil && draft != file?.content }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.canvas.ignoresSafeArea())
                .navigationTitle(name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
        }
        .tint(Theme.tint)
        .interactiveDismissDisabled(edited)
        .task { await load() }
        .alert(
            "Could not save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
        ) {
            Button("Save anyway", role: .destructive) { save(overwriting: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
        .confirmationDialog("Discard your changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { draft = nil }
        }
    }

    @ViewBuilder private var content: some View {
        if let file {
            if let draft {
                CodeTextView(
                    text: Binding(get: { draft }, set: { self.draft = $0 }), editable: true)
            } else if file.binary {
                ContentUnavailableView(
                    "No preview", systemImage: "doc",
                    description: Text("\(name) is not text, so it cannot be shown here."))
            } else if file.isMarkdown && !showsSource {
                MarkdownDocumentView(blocks: blocks).equatable()
            } else {
                CodeTextView(text: .constant(file.content), editable: false)
            }
        } else if let failure {
            ContentUnavailableView {
                Label("Could not open the file", systemImage: "exclamationmark.triangle")
            } description: {
                Text(failure)
            } actions: {
                Button("Try again") { Task { await load() } }
            }
        } else {
            ProgressView()
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if draft != nil {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { if edited { confirmingDiscard = true } else { draft = nil } }
            }
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView()
                } else {
                    Button("Save") { save(overwriting: false) }.disabled(!edited)
                }
            }
        } else {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", systemImage: "xmark") { dismiss() }
            }
            if let file, !file.binary {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Edit", systemImage: "pencil") { draft = file.content }
                    if let shared { ShareLink(item: shared) }
                    Menu("More", systemImage: "ellipsis") {
                        if file.isMarkdown {
                            Picker("View", selection: $showsSource) {
                                Label("Rendered", systemImage: "doc.richtext").tag(false)
                                Label("Source", systemImage: "chevron.left.forwardslash.chevron.right")
                                    .tag(true)
                            }
                        }
                        Button("Copy contents", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = file.content
                        }
                        Button("Copy path", systemImage: "link") { UIPasteboard.general.string = path }
                    }
                }
            }
        }
    }

    private func load() async {
        failure = nil
        do {
            show(try await api.file(agentId: agentId, path: path))
        } catch {
            failure = describe(error)
        }
    }

    private func show(_ file: AgentFile) {
        self.file = file
        blocks = file.isMarkdown && !file.binary ? MarkdownBlock.parse(file.content) : []
        // A copy to hand to the share sheet, under the file's own name.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shared", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent(name)
        shared = (try? file.content.write(to: copy, atomically: true, encoding: .utf8)) != nil ? copy : nil
    }

    /// Saves the draft. Unless overwriting, the Agent refuses when the file
    /// changed since it was read, which is likely while the Agent works.
    private func save(overwriting: Bool) {
        guard let file, let draft else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let written = try await api.write(
                    agentId: agentId, path: path, content: draft,
                    expectedMtimeMs: overwriting ? nil : file.mtimeMs)
                show(
                    AgentFile(
                        path: file.path, content: draft, binary: false, mimeType: file.mimeType,
                        mtimeMs: written))
                self.draft = nil
            } catch {
                saveError = describe(error)
            }
        }
    }
}

/// A markdown document laid out as a page.
struct MarkdownDocumentView: View, Equatable {
    let blocks: [MarkdownBlock]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    row(block)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
    }

    @ViewBuilder private func row(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(MarkdownText.inline(text))
                .font(Self.headingFont(level))
                .padding(.top, level <= 2 ? 10 : 4)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            Text(MarkdownText.inline(text)).lineSpacing(3)
        case .item(let depth, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Self.mark(marker).frame(minWidth: 18, alignment: .trailing)
                Text(MarkdownText.inline(text)).lineSpacing(3)
            }
            .padding(.leading, CGFloat(depth) * 18)
            .padding(.top, -6)
        case .quote(let text):
            Text(MarkdownText.inline(text))
                .foregroundStyle(.secondary)
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5).fill(Color.primary.opacity(0.2)).frame(width: 3)
                }
        case .code(let text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text).font(.callout.monospaced())
            }
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        case .table(let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, cells in
                        GridRow {
                            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                                Text(MarkdownText.inline(cell))
                                    .font(index == 0 ? .callout.weight(.semibold) : .callout)
                            }
                        }
                        if index == 0 { Divider() }
                    }
                }
                .padding(12)
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        case .rule:
            Divider().padding(.vertical, 4)
        }
    }

    private static func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .title.weight(.bold)
        case 2: return .title2.weight(.semibold)
        case 3: return .title3.weight(.semibold)
        default: return .headline
        }
    }

    @ViewBuilder private static func mark(_ marker: MarkdownBlock.Marker) -> some View {
        switch marker {
        case .bullet: Text("•").foregroundStyle(.secondary)
        case .number(let number): Text("\(number).").foregroundStyle(.secondary).monospacedDigit()
        case .task(let done):
            Image(systemName: done ? "checkmark.square.fill" : "square")
                .foregroundStyle(done ? Theme.tint : Color.secondary)
                .accessibilityLabel(done ? "Done" : "To do")
        }
    }
}

/// Plain text in the system's text view, which lays out a long file a
/// screen at a time and brings the full editing keyboard with it.
struct CodeTextView: UIViewRepresentable {
    @Binding var text: String
    let editable: Bool
    var monospaced = true

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.font = monospaced
            ? UIFontMetrics(forTextStyle: .body)
                .scaledFont(for: .monospacedSystemFont(ofSize: 14, weight: .regular))
            : .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 16, left: 14, bottom: 24, right: 14)
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.spellCheckingType = .no
        view.keyboardDismissMode = .interactive
        view.alwaysBounceVertical = true
        view.delegate = context.coordinator
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.text = $text
        if view.isEditable != editable { view.isEditable = editable }
        if !context.coordinator.typing, view.text != text { view.text = text }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        /// Set while a keystroke is being reported, so that the view's own
        /// text is not written back over it.
        var typing = false

        init(text: Binding<String>) { self.text = text }

        func textViewDidChange(_ view: UITextView) {
            typing = true
            text.wrappedValue = view.text
            typing = false
        }
    }
}
