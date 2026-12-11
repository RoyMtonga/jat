import SwiftUI

struct TerminalGitInspector: View {
    @ObservedObject var model: TerminalGitWorkspace
    let selection: TerminalGitWorkspace.Inspector
    let goBack: () -> Void

    @State private var query = ""
    @State private var currentMatch: String?
    @State private var matchCase = false
    @State private var commitHeaderExpanded = true
    @State private var commitMessageExpanded = true
    @State private var collapsedFileFolders: Set<String> = []
    @AppStorage("jat.git.splitDiff") private var split = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(action: goBack) {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Back to Terminal")
                .help("Back to Terminal")
                Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button { model.showingOutput = true } label: { Image(systemName: "text.alignleft") }
                    .accessibilityLabel("Show Git Output")
                    .help("Show Git Output")
                if case .commit = selection {
                    let graphAction = model.fromGraph ? "Back to Graph" : "Open Graph"
                    Button {
                        model.inspect(.graph)
                    } label: {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                    }
                    .accessibilityLabel(graphAction)
                    .help(graphAction)
                }
            }
            .padding(10)
            Divider()
            ZStack {
                if selection == .graph || model.fromGraph {
                    HStack(spacing: 0) {
                        graph
                        if let commit = model.graphCommit {
                            Divider()
                            commitDetails(commit)
                                .frame(minWidth: 215, idealWidth: 275, maxWidth: 295)
                        }
                    }
                    .opacity(selection == .graph ? 1 : 0)
                    .allowsHitTesting(selection == .graph)
                    .accessibilityHidden(selection != .graph)
                }
                if selection != .graph { patch }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .onChange(of: model.graphCommit?.id) { _ in
            commitHeaderExpanded = true
            commitMessageExpanded = true
        }
    }

    private var title: String {
        switch selection {
        case .graph: return "Commit Graph"
        case .change(let change): return "\(change.staged ? "Staged" : "Unstaged") · \(change.path)"
        case .commit(let commit):
            let comparison = commit.parents.count > 1 ? " · Compared to first parent" : ""
            return "\(commit.id.prefix(8)) · \(commit.subject)\(comparison)"
        }
    }

    private var patch: some View {
        Group {
            if let error = model.diffError {
                GitInlineRetry(message: "Couldn’t load the diff.", details: error) {
                    model.inspect(selection, returningToGraph: model.fromGraph, path: model.jumpPath)
                }
                .padding()
            } else if let diff = model.diff {
                TerminalGitDiffView(patch: diff, split: $split, jumpPath: model.jumpPath,
                                    commit: reviewedCommit, details: model.details,
                                    fileVisibility: model.setDiffFileVisible)
                    .id(title)
            } else {
                ProgressView().padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var reviewedCommit: TerminalGit.Commit? {
        if case .commit(let commit) = selection { return commit }
        return nil
    }

    private func commitDetails(_ commit: TerminalGit.Commit) -> some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        commitHeaderExpanded.toggle()
                    }
                } label: {
                    Image(systemName: commitHeaderExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(commitHeaderExpanded ? "Collapse commit details" : "Expand commit details")
                .help(commitHeaderExpanded ? "Collapse Commit Details" : "Expand Commit Details")

                Spacer()

                Button {
                    model.selectGraphCommit(nil)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Close Commit Details")
                .help("Close Commit Details")
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)

            if commitHeaderExpanded {
                VStack(spacing: 8) {
                    Image(systemName: "person")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .background(Color.primary.opacity(0.055), in: Circle())
                        .overlay {
                            Circle().strokeBorder(Color.primary.opacity(0.12))
                        }
                        .accessibilityHidden(true)

                    Text(commit.author)
                        .font(.title3.weight(.medium))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    Text((model.details?.date ?? commit.date).formatted(date: .abbreviated, time: .shortened))
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 11) {
                        if let details = model.details, !details.email.isEmpty {
                            Label(details.email, systemImage: "envelope")
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(.secondary)
                                .help(details.email)
                        }

                        HStack(spacing: 6) {
                            Image(systemName: "number").foregroundStyle(.secondary)
                            Text(commit.id)
                                .font(.callout.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                                .help(commit.id)
                            Spacer(minLength: 0)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(commit.id, forType: .string)
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Copy Commit SHA")
                            .help("Copy Commit SHA")
                        }

                        if let url = model.details?.remoteURL {
                            Link(destination: url) {
                                Label("View on \(remoteServiceName(url))", systemImage: "link")
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .help(url.absoluteString)
                        }

                        if let refs = model.refs[commit.id], !refs.isEmpty {
                            Text(refs.joined(separator: " · "))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 10)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
                .transition(.opacity)
            }
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            commitMessageExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: commitMessageExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text("Message").font(.headline)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(commitMessageExpanded ? "Collapse Message" : "Expand Message")

                    if commitMessageExpanded {
                        Text(model.details?.message ?? commit.subject)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 14)
                            .transition(.opacity)
                    }

                    Divider()

                    if let details = model.details {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Label {
                                    Text("\(details.files.count) Changed Files")
                                        .lineLimit(2)
                                } icon: {
                                    Image(systemName: "list.bullet.indent")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                }
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                                Spacer(minLength: 0)
                                TerminalGitDiffCounts(
                                    additions: details.files.compactMap(\.additions).reduce(0, +),
                                    deletions: details.files.compactMap(\.deletions).reduce(0, +)
                                )
                            }
                            fileTree(GitFileNode.tree(details.files), commit: commit)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    } else if let error = model.detailsError {
                        GitInlineRetry(message: "Couldn’t load commit details.", details: error) {
                            model.selectGraphCommit(commit)
                        }
                        .padding(14)
                    } else {
                        ProgressView().controlSize(.small).padding(14)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            Button {
                model.showGraphCommit(commit)
            } label: {
                Label("View Commit", systemImage: "point.bottomleft.forward.to.point.topright.scurvepath")
                    .frame(maxWidth: .infinity)
            }
            .padding(10)
        }
        .background(Color.primary.opacity(0.025))
        .id(commit.id)
    }

    private func remoteServiceName(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        if host == "github.com" { return "GitHub" }
        if host == "gitlab.com" { return "GitLab" }
        if host == "dev.azure.com" || host.hasSuffix(".visualstudio.com") { return "Azure DevOps" }
        return host
    }

    private func fileTree(
        _ nodes: [GitFileNode],
        depth: Int = 0,
        commit: TerminalGit.Commit
    ) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 0) {
                ForEach(nodes) { node in
                    if let children = node.children {
                        VStack(alignment: .leading, spacing: 0) {
                            Button {
                                if collapsedFileFolders.contains(node.id) {
                                    collapsedFileFolders.remove(node.id)
                                } else {
                                    collapsedFileFolders.insert(node.id)
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    treeGuides(depth)
                                    Image(systemName: collapsedFileFolders.contains(node.id)
                                          ? "chevron.right" : "chevron.down")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 10)
                                    Image(systemName: "folder")
                                        .foregroundStyle(.secondary)
                                        .frame(width: 16)
                                    Text(node.name)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 2)
                                }
                                .font(.callout)
                                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(
                                "\(collapsedFileFolders.contains(node.id) ? "Expand" : "Collapse") \(node.name) folder"
                            )

                            if !collapsedFileFolders.contains(node.id) {
                                fileTree(children, depth: depth + 1, commit: commit)
                            }
                        }
                    } else if let file = node.file {
                        Button { model.showGraphCommit(commit, path: file.path) } label: {
                            HStack(spacing: 6) {
                                treeGuides(depth)
                                Color.clear.frame(width: 10)
                                Image(systemName: "doc")
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 16)
                                Text(node.name)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 2)
                                TerminalGitDiffCounts(additions: file.additions, deletions: file.deletions)
                            }
                            .font(.callout)
                            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(file.previousPath.map { "\($0) → \(file.path)" } ?? file.path)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        )
    }

    private func treeGuides(_ depth: Int) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<depth, id: \.self) { _ in
                Color.primary.opacity(0.12)
                    .frame(width: 1, height: 28)
                    .frame(width: 12)
            }
        }
    }

    private var matches: [TerminalGit.Commit] {
        guard !query.isEmpty else { return [] }
        let options: String.CompareOptions = matchCase ? [.literal] : [.caseInsensitive]
        return model.commits.filter { commit in
            ([commit.subject, commit.author, commit.id] + model.refs[commit.id, default: []])
                .contains { $0.range(of: query, options: options) != nil }
        }
    }

    private var graph: some View {
        GeometryReader { geometry in
            graphContent(width: geometry.size.width)
        }
    }

    private func graphContent(width availableWidth: CGFloat) -> some View {
        ScrollViewReader { proxy in
            let results = matches
            let width = laneWidth
            let subjectWidth = max(245, availableWidth - width - 525)
            let index = results.firstIndex { $0.id == currentMatch }
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    TextField("Search loaded commits", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            if let currentMatch, let commit = results.first(where: { $0.id == currentMatch }) {
                                model.selectGraphCommit(commit)
                            }
                        }
                    Toggle(isOn: $matchCase) { Label("Match Case", systemImage: "textformat") }
                        .toggleStyle(.button)
                        .labelStyle(.iconOnly)
                        .help("Match Case")
                    Button {
                        moveMatch(-1, results: results, proxy: proxy)
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .help("Previous Match")
                    .disabled(results.isEmpty)
                    Button {
                        moveMatch(1, results: results, proxy: proxy)
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .help("Next Match")
                    .disabled(results.isEmpty)
                    Text("\(index.map { $0 + 1 } ?? 0)/\(results.count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text("\(model.commits.count) loaded")
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                Divider()
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        Section {
                            ForEach(Array(zip(model.commits, model.graph)), id: \.0.id) { commit, row in
                                Button { model.selectGraphCommit(commit) } label: {
                                    graphRow(commit, row: row, width: width, subjectWidth: subjectWidth)
                                        .background(model.graphCommit?.id == commit.id
                                                    ? Color.accentColor.opacity(0.25)
                                                    : (currentMatch == commit.id ? Color.accentColor.opacity(0.12) : .clear))
                                }
                                .buttonStyle(.plain)
                                .id(commit.id)
                            }
                            if model.hasMore {
                                Button("Load More") { Task { await model.loadHistory() } }
                                    .disabled(model.loadingHistory)
                                    .padding(10)
                            }
                            if model.loadingHistory { ProgressView().padding(10) }
                            if model.commits.isEmpty && !model.loadingHistory {
                                if model.historyError == nil && model.refreshError == nil {
                                    Text("No commits").foregroundStyle(.secondary).padding(10)
                                }
                            }
                        } header: {
                            HStack(spacing: 10) {
                                column("Refs", width: 154)
                                column("Graph", width: width)
                                column("Description", width: subjectWidth)
                                column("Date", width: 110)
                                column("Author", width: 116)
                                column("Commit", width: 75)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(height: 27)
                            .background(.background)
                            .overlay(alignment: .bottom) { Divider() }
                        }
                    }
                    .padding(.horizontal, 10)
                }
            }
            .onChange(of: query) { _ in
                currentMatch = nil
                moveMatch(1, results: matches, proxy: proxy)
            }
            .onChange(of: matchCase) { _ in
                currentMatch = nil
                moveMatch(1, results: matches, proxy: proxy)
            }
        }
    }

    private func moveMatch(_ offset: Int, results: [TerminalGit.Commit], proxy: ScrollViewProxy) {
        guard !results.isEmpty else { return }
        let current = results.firstIndex { $0.id == currentMatch } ?? (offset > 0 ? -1 : 0)
        let index = (current + offset + results.count) % results.count
        currentMatch = results[index].id
        proxy.scrollTo(results[index].id, anchor: .center)
    }

    private func column(_ text: String, width: CGFloat) -> some View {
        Text(text).lineLimit(1).frame(width: width, alignment: .leading)
    }

    private func graphRow(_ commit: TerminalGit.Commit, row: TerminalGit.GraphRow,
                          width: CGFloat, subjectWidth: CGFloat) -> some View {
        var refs = model.refs[commit.id, default: []]
        let branch = model.snapshot.branch
        if refs.first == "HEAD", let branchIndex = refs.dropFirst().firstIndex(of: branch) {
            refs.remove(at: branchIndex)
            refs[0] = "HEAD → " + branch
        }
        let color = GraphLanesView.color(row.color)
        return HStack(spacing: 10) {
            HStack(spacing: 4) {
                if let first = refs.first {
                    Text(first).lineLimit(1).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(color.opacity(0.17), in: RoundedRectangle(cornerRadius: 4))
                    if refs.count > 1 {
                        Text("+\(refs.count - 1)").fixedSize().foregroundStyle(.secondary)
                    }
                }
            }
            .font(.caption.monospaced())
            .frame(width: 154, alignment: .leading)
            .help(refs.joined(separator: "\n"))
            GraphLanesView(row: row).frame(width: width).accessibilityHidden(true)
            column(commit.subject, width: subjectWidth).help(commit.subject)
            column(commit.date.formatted(date: .abbreviated, time: .shortened), width: 110)
                .foregroundStyle(.secondary)
            column(commit.author, width: 116).help(commit.author)
            column(String(commit.id.prefix(8)), width: 75).monospaced().foregroundStyle(.secondary)
        }
        .frame(height: 29)
        .contentShape(Rectangle())
    }

    private var laneWidth: CGFloat {
        // A shared lane width keeps columns aligned when moving through history.
        let widest = model.graph.reduce(0) { max($0, $1.lane, $1.outgoing.map(\.to).max() ?? 0) }
        return CGFloat(widest + 1) * 12 + 8
    }
}

private struct GraphLanesView: View {
    let row: TerminalGit.GraphRow
    private static let colors: [Color] = [.cyan, .purple, .orange, .mint, .pink, .yellow, .blue]
    static func color(_ index: Int) -> Color { colors[index % colors.count] }

    var body: some View {
        Canvas { context, size in
            let middle = size.height / 2
            func x(_ lane: Int) -> CGFloat { min(8 + CGFloat(lane) * 12, size.width - 5) }
            func draw(_ edge: TerminalGit.GraphRow.Edge, from y1: CGFloat, to y2: CGFloat) {
                let start = CGPoint(x: x(edge.from), y: y1)
                let end = CGPoint(x: x(edge.to), y: y2)
                var path = Path()
                path.move(to: start)
                path.addCurve(to: end, control1: CGPoint(x: start.x, y: (y1 + y2) / 2),
                              control2: CGPoint(x: end.x, y: (y1 + y2) / 2))
                context.stroke(path, with: .color(Self.color(edge.color)), lineWidth: 1.5)
            }
            for edge in row.incoming { draw(edge, from: 0, to: middle) }
            for edge in row.outgoing { draw(edge, from: middle, to: size.height) }
            let dot = CGRect(x: x(row.lane) - 3, y: middle - 3, width: 6, height: 6)
            context.fill(Path(ellipseIn: dot), with: .color(Self.color(row.color)))
        }
    }
}

private struct GitFileNode: Identifiable {
    let id: String
    let name: String
    let file: TerminalGit.ChangedFile?
    let children: [GitFileNode]?

    static func tree(_ files: [TerminalGit.ChangedFile], prefix: String = "") -> [GitFileNode] {
        var nodes: [GitFileNode] = []
        var folders: [String: [TerminalGit.ChangedFile]] = [:]
        for file in files {
            let relative = file.path.dropFirst(prefix.count)
            if let slash = relative.firstIndex(of: "/") {
                folders[String(relative[..<slash]), default: []].append(file)
            } else {
                nodes.append(.init(id: file.path, name: String(relative), file: file, children: nil))
            }
        }
        let directories = folders.keys.sorted().map { name in
            let directory = prefix + name + "/"
            return GitFileNode(id: directory, name: name, file: nil,
                               children: tree(folders[name, default: []], prefix: directory))
        }
        return directories + nodes.sorted { $0.name < $1.name }
    }
}
