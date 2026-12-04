import PlatformAppCore
import PlatformKit
import SafariServices
import SwiftUI

/// What one Agent has made and keeps: its artifacts, and the files of its
/// home, read a folder at a time as each is opened.
@MainActor @Observable
final class AgentLibrary {
    private(set) var artifacts: [LibraryArtifact]?
    private(set) var artifactsError: String?
    private(set) var listings: [String: DirListing] = [:]
    private(set) var filesError: String?
    private(set) var expanded: Set<String> = []
    private(set) var loading: Set<String> = []
    private(set) var volume: HomeVolume?
    var showsHidden = false

    /// One row of the file tree.
    struct Node: Identifiable, Equatable {
        let path: String
        let entry: DirEntry
        let depth: Int
        var id: String { path }
    }

    /// The tree as rows, each open folder followed by what is in it.
    var nodes: [Node] { rows(in: "", depth: 0) }

    var hiddenAtHome: Int { listings[""]?.sorted.filter { $0.name.hasPrefix(".") }.count ?? 0 }

    private func rows(in folder: String, depth: Int) -> [Node] {
        guard let listing = listings[folder] else { return [] }
        return listing.sorted.flatMap { entry -> [Node] in
            if entry.name.hasPrefix("."), !showsHidden { return [] }
            let path = folder.isEmpty ? entry.name : "\(folder)/\(entry.name)"
            let node = Node(path: path, entry: entry, depth: depth)
            return entry.isDirectory && expanded.contains(path)
                ? [node] + rows(in: path, depth: depth + 1) : [node]
        }
    }

    /// Reads the artifacts, and the files when the Agent is up to serve them.
    func load(api: PlatformAPI, agentId: String, awake: Bool) async {
        async let made = Result { try await api.artifacts(agentId: agentId) }
        if awake {
            async let space = try? api.volume(agentId: agentId)
            // The folders already open are read again, so a refresh keeps
            // the tree as the person left it.
            for folder in [""] + expanded.sorted() {
                await read(folder, api: api, agentId: agentId)
            }
            volume = await space ?? volume
        }
        switch await made {
        case .success(let artifacts):
            self.artifacts = artifacts
            artifactsError = nil
        case .failure(let error):
            if artifacts == nil { artifactsError = describe(error) }
        }
    }

    func toggle(_ folder: String, api: PlatformAPI, agentId: String) async {
        if expanded.contains(folder) {
            expanded.remove(folder)
            return
        }
        expanded.insert(folder)
        if listings[folder] == nil { await read(folder, api: api, agentId: agentId) }
    }

    private func read(_ folder: String, api: PlatformAPI, agentId: String) async {
        loading.insert(folder)
        defer { loading.remove(folder) }
        do {
            let listing = try await api.directory(agentId: agentId, path: folder)
            listings[folder] = listing
            if folder.isEmpty { filesError = listing.ok ? nil : listing.error ?? "Could not read the files" }
        } catch {
            if folder.isEmpty, listings[""] == nil { filesError = describe(error) }
        }
    }
}

func describe(_ error: Error) -> String {
    (error as? TRPCError)?.message ?? error.localizedDescription
}

extension Result where Failure == Error {
    /// The outcome of an async call, so that it can run beside others.
    init(_ body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}

/// The Library page of an Agent's drawer.
struct LibraryList: View {
    let workspace: Workspace
    let agent: Agent

    @State private var library = AgentLibrary()
    @State private var file: OpenFile?
    @State private var page: WebPage?
    @State private var waking = false

    struct OpenFile: Identifiable {
        let path: String
        var id: String { path }
    }

    struct WebPage: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private var awake: Bool { agent.state.isAwake }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                SectionTitle("Artifacts")
                artifacts
                SectionTitle("Files")
                files
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 96)
            .animation(.snappy(duration: 0.25), value: library.nodes)
        }
        .refreshable { await load() }
        .task(id: awake) { await load() }
        .sheet(item: $file) { file in
            FileView(api: workspace.api, agentId: agent.id, path: file.path)
        }
        .fullScreenCover(item: $page) { page in
            SafariView(url: page.url).ignoresSafeArea()
        }
    }

    private func load() async {
        await library.load(api: workspace.api, agentId: agent.id, awake: awake)
    }

    // MARK: Artifacts

    @ViewBuilder private var artifacts: some View {
        if let artifacts = library.artifacts {
            if artifacts.isEmpty {
                Note("Nothing here yet. What \(agent.name) publishes shows up here.")
            }
            ForEach(artifacts) { artifact in
                let url = artifact.webURL(host: workspace.host)
                Button {
                    page = WebPage(url: url)
                } label: {
                    HStack(spacing: 12) {
                        Glyph(Self.symbol(artifact: artifact))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(artifact.title.isEmpty ? artifact.fileName : artifact.title)
                                .font(.callout).lineLimit(1)
                            Text(Self.caption(artifact)).font(.footnote).foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(RowButtonStyle())
                .contextMenu {
                    Button("Open in Safari", systemImage: "safari") { UIApplication.shared.open(url) }
                    ShareLink(item: url)
                    Button("Copy link", systemImage: "link") { UIPasteboard.general.url = url }
                }
            }
        } else if let error = library.artifactsError {
            Note(error)
        } else {
            Loading()
        }
    }

    // MARK: Files

    @ViewBuilder private var files: some View {
        if !awake && library.listings[""] == nil {
            VStack(alignment: .leading, spacing: 12) {
                Text(
                    agent.state.isComingUp
                        ? "\(agent.name) is starting. Its files will show in a moment."
                        : "\(agent.name) is asleep, and its files are read from it while it is up."
                )
                .font(.callout).foregroundStyle(.secondary)
                if !agent.state.isComingUp {
                    Button {
                        wake()
                    } label: {
                        HStack(spacing: 8) {
                            if waking { ProgressView().controlSize(.small) }
                            Text(waking ? "Waking" : "Wake \(agent.name)")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(waking)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else if library.listings[""] != nil {
            let nodes = library.nodes
            ForEach(nodes) { node in
                Button {
                    if node.entry.isDirectory {
                        Task { await library.toggle(node.path, api: workspace.api, agentId: agent.id) }
                    } else {
                        file = OpenFile(path: node.path)
                    }
                } label: {
                    FileRow(
                        node: node, open: library.expanded.contains(node.path),
                        loading: library.loading.contains(node.path))
                }
                .buttonStyle(RowButtonStyle())
                .contextMenu {
                    Button("Copy path", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = node.path
                    }
                }
                .transition(.opacity)
            }
            if nodes.isEmpty && library.hiddenAtHome == 0 { Note("No files yet.") }
            if library.hiddenAtHome > 0 {
                Button(library.showsHidden ? "Hide hidden files" : "Show hidden files") {
                    library.showsHidden.toggle()
                }
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            if let volume = library.volume, volume.totalBytes > 0 {
                Storage(volume: volume)
            }
        } else if let error = library.filesError {
            Note(error)
        } else {
            Loading()
        }
    }

    private func wake() {
        waking = true
        Task {
            defer { waking = false }
            try? await workspace.api.wake(agentId: agent.id)
            // The Agent takes a little while to come up; the page fills in
            // as soon as the workspace sees it awake.
            for _ in 0..<20 {
                await workspace.refresh()
                if workspace.agent(agent.id)?.state.isAsleep == false { return }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    // MARK: Words and symbols

    private static func caption(_ artifact: LibraryArtifact) -> String {
        var parts = [artifact.fileName]
        if let date = PlatformDate.parse(artifact.updatedAt) { parts.append(ThreadRow.age(date)) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func symbol(artifact: LibraryArtifact) -> String {
        switch artifact.kind {
        case "html": return "globe"
        case "markdown": return "doc.richtext"
        case "image": return "photo"
        default: return symbol(file: artifact.fileName)
        }
    }

    static func symbol(file name: String) -> String {
        switch name.split(separator: ".").last.map({ $0.lowercased() }) ?? "" {
        case "md", "markdown", "txt", "rtf": return "doc.text"
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "heic": return "photo"
        case "json", "yaml", "yml", "toml", "xml", "plist": return "curlybraces"
        case "html", "htm": return "globe"
        case "pdf": return "doc.richtext"
        case "csv", "tsv", "xlsx": return "tablecells"
        case "zip", "gz", "tar", "tgz": return "doc.zipper"
        case "swift", "ts", "tsx", "js", "jsx", "py", "rb", "go", "rs", "c", "h", "cpp", "java", "sh", "css",
            "sql":
            return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }
}

/// A folder or file in the tree, indented by how deep it sits.
private struct FileRow: View {
    let node: AgentLibrary.Node
    let open: Bool
    let loading: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(open ? 90 : 0))
                .frame(width: 12)
                // A file keeps the chevron's room, so names line up.
                .opacity(node.entry.isDirectory ? 1 : 0)
            Glyph(node.entry.isDirectory ? "folder" : LibraryList.symbol(file: node.entry.name))
            Text(node.entry.name)
                .font(.callout)
                .foregroundStyle(node.entry.name.hasPrefix(".") ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if loading { ProgressView().controlSize(.small) }
        }
        .padding(.leading, CGFloat(node.depth) * 18)
        .accessibilityLabel(node.entry.isDirectory ? "\(node.entry.name), folder" : node.entry.name)
    }
}

private struct Glyph: View {
    let systemImage: String

    init(_ systemImage: String) { self.systemImage = systemImage }

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 22, height: 22)
    }
}

private struct Note: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
    }
}

private struct Loading: View {
    var body: some View {
        ProgressView().controlSize(.small)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
    }
}

/// How full the Agent's home is.
private struct Storage: View {
    let volume: HomeVolume

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: min(1, volume.usedBytes / volume.totalBytes))
                .tint(volume.full ? .red : Theme.tint)
            Text(
                "\(Self.size(volume.usedBytes)) of \(Self.size(volume.totalBytes)) used"
                    + (volume.full ? ". The home is full." : "")
            )
            .font(.footnote)
            .foregroundStyle(volume.full ? Color.red : Color.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.top, 18)
        .accessibilityElement(children: .combine)
    }

    private static func size(_ bytes: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// A web page in the system's in-app browser.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
