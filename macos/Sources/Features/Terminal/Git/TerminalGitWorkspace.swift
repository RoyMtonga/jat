import SwiftUI

@MainActor
final class TerminalGitWorkspace: ObservableObject {
    enum Inspector: Equatable {
        case change(TerminalGit.Change)
        case commit(TerminalGit.Commit)
        case graph
    }

    @Published private(set) var root: String?
    @Published private(set) var snapshot = TerminalGit.Snapshot()
    @Published private(set) var context: TerminalGit.Context?
    @Published private(set) var tabRepositories: [String] = []
    @Published private(set) var commits: [TerminalGit.Commit] = []
    @Published private(set) var graph: [TerminalGit.GraphRow] = []
    @Published private(set) var refs: [String: [String]] = [:]
    @Published private(set) var hasMore = false
    @Published private(set) var loadingHistory = false
    @Published private(set) var inspector: Inspector?
    @Published private(set) var diff: TerminalGitPatch?
    @Published private(set) var diffError: String?
    @Published private(set) var graphCommit: TerminalGit.Commit?
    @Published private(set) var details: TerminalGit.CommitDetails?
    @Published private(set) var detailsError: String?
    @Published private(set) var fromGraph = false
    @Published private(set) var jumpPath: String?
    @Published var draft = ""
    @Published private(set) var generatingCommitMessage = false
    @Published private(set) var busy = false
    @Published var error: String?

    private var drafts: [String: String] = [:]
    private var tips: [TerminalGit.Ref] = []
    private var lanes = TerminalGit.GraphLanes()
    private var version = 0
    private var historyVersion = 0
    private var inspection: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var knownTabDirectories: Set<String>?

    var workingTreeDiffTotals: TerminalGit.LineCounts? {
        let counts = snapshot.changes.compactMap(\.counts)
        guard !counts.isEmpty else { return nil }
        return .init(
            additions: counts.reduce(0) { $0 + $1.additions },
            deletions: counts.reduce(0) { $0 + $1.deletions }
        )
    }

    var canPushToRemote: Bool {
        !snapshot.branch.isEmpty && snapshot.branch != "(detached)"
    }

    func discoverRepositories(_ directories: Set<String>) async {
        guard directories != knownTabDirectories else { return }
        do {
            let repositories = try await TerminalGit.run {
                Set(directories.compactMap { try? TerminalGit.resolve($0) }).sorted()
            }
            try Task.checkCancellation()
            knownTabDirectories = directories
            tabRepositories = repositories
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    func follow(_ directory: String?, pinned: String?) async {
        let context = pinned ?? directory
        do {
            let resolved: String?
            if let context {
                resolved = try await TerminalGit.run { try TerminalGit.resolve(context) }
            } else {
                resolved = nil
            }
            try Task.checkCancellation()
            setRoot(resolved)
        } catch is CancellationError {
            return
        } catch {
            setRoot(nil)
            self.error = error.localizedDescription
        }
    }

    private func setRoot(_ next: String?) {
        guard root != next else { return }
        if let root { drafts[root] = draft }
        root = next
        draft = next.flatMap { drafts[$0] } ?? ""
        version += 1
        resetHistory()
        snapshot = .init()
        context = nil
        inspect(nil)
        error = nil
    }

    private func resetHistory() {
        historyVersion += 1
        tips = []
        refs = [:]
        commits = []
        graph = []
        lanes = .init()
        hasMore = false
        loadingHistory = false
    }

    func refresh(history: Bool) async {
        guard let root else { return }
        let generation = version
        do {
            let result = try await TerminalGit.run {
                let snapshot = try TerminalGit.snapshot(root)
                let refs = history ? try TerminalGit.refs(root, head: snapshot.head) : []
                return (snapshot, refs, try TerminalGit.context(root))
            }
            guard version == generation else { return }
            snapshot = result.0
            if context != result.2 { context = result.2 }
            if history, result.1 != tips {
                resetHistory()
                tips = result.1
                refs = Dictionary(grouping: tips, by: \.id).mapValues { $0.map(\.name) }
            }
            if history && commits.isEmpty { await loadHistory() }
        } catch is CancellationError {
        } catch {
            if version == generation { self.error = error.localizedDescription }
        }
    }

    func loadHistory() async {
        guard let root, !tips.isEmpty, !loadingHistory, commits.isEmpty || hasMore else { return }
        let generation = historyVersion
        let offset = commits.count
        let refs = tips
        loadingHistory = true
        defer { if generation == historyVersion { loadingHistory = false } }
        do {
            let result = try await TerminalGit.run { try TerminalGit.history(root, refs: refs, offset: offset) }
            guard generation == historyVersion else { return }
            let page = result.prefix(TerminalGit.pageSize)
            graph.append(contentsOf: page.map { lanes.append($0) })
            commits.append(contentsOf: page)
            hasMore = result.count > page.count
        } catch is CancellationError {
        } catch {
            if generation == historyVersion { self.error = error.localizedDescription }
        }
    }

    func selectGraphCommit(_ commit: TerminalGit.Commit?) {
        detailTask?.cancel()
        graphCommit = commit
        details = nil
        detailsError = nil
        guard let commit, let root else { return }
        detailTask = Task {
            do {
                details = try await TerminalGit.run { try TerminalGit.details(commit, in: root) }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                detailsError = error.localizedDescription
            }
        }
    }

    func showGraphCommit(_ commit: TerminalGit.Commit, path: String? = nil) {
        inspect(.commit(commit), returningToGraph: true, path: path)
    }

    func inspect(_ selection: Inspector?, returningToGraph: Bool = false, path: String? = nil) {
        let preserveGraph = returningToGraph || (selection == .graph && fromGraph)
        if !preserveGraph {
            if case .commit(let commit) = selection {
                selectGraphCommit(commit)
            } else {
                selectGraphCommit(nil)
            }
        }
        fromGraph = returningToGraph
        jumpPath = path
        inspection?.cancel()
        inspector = selection
        diff = nil
        diffError = nil
        guard let root, let selection, selection != .graph else { return }
        inspection = Task {
            do {
                diff = try await TerminalGit.run {
                    switch selection {
                    case .change(let item):
                        let raw = try TerminalGit.changeDiff(item, in: root)
                        return TerminalGit.reviewPatch(raw, path: item.path, in: root,
                                                      before: item.staged ? "HEAD" : "",
                                                      after: item.staged ? "" : nil,
                                                      workingTree: !item.staged)
                    case .commit(let commit):
                        let raw = try TerminalGit.commitDiff(commit, in: root, path: nil)
                        return TerminalGit.reviewPatch(raw, in: root, before: commit.parents.first,
                                                       after: commit.id, workingTree: false)
                    case .graph:
                        return TerminalGitPatch("")
                    }
                }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                diffError = error.localizedDescription
            }
        }
    }

    func stage(_ change: TerminalGit.Change) async {
        let paths = [change.path] + (change.previousPath.map { [$0] } ?? [])
        if change.staged {
            await mutate(unstage(paths))
        } else {
            await mutate(["add", "-A", "--"] + paths)
        }
    }

    func stageAll(staged: Bool) async {
        await mutate(staged ? unstage(["."]) : ["add", "-A", "--", "."])
    }

    private func unstage(_ paths: [String]) -> [String] {
        let args = snapshot.head == nil ? ["rm", "--cached", "-r", "-f"] : ["reset", "-q", "HEAD"]
        return args + ["--"] + paths
    }

    func commit() async {
        let message = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, snapshot.changes.contains(where: \.staged) else { return }
        await mutate(["commit", "-m", message], committedDraft: draft)
    }

    func generateCommitMessage(in requestedRoot: String, replacing originalDraft: String) async {
        guard root == requestedRoot, draft == originalDraft, !busy, !generatingCommitMessage else { return }
        let generation = version
        generatingCommitMessage = true
        error = nil
        defer { generatingCommitMessage = false }

        do {
            let patch = try await TerminalGit.run { try TerminalGit.stagedPatch(in: requestedRoot) }
            guard version == generation, draft == originalDraft else { return }
            guard !patch.isEmpty else {
                throw TerminalGit.Failure(message: "Stage changes before generating a commit message.")
            }
            let message = try await TerminalGitCommitMessage.generate(from: patch)
            guard version == generation, draft == originalDraft else { return }
            let currentPatch = try await TerminalGit.run { try TerminalGit.stagedPatch(in: requestedRoot) }
            guard version == generation, draft == originalDraft else { return }
            guard currentPatch == patch else {
                throw TerminalGit.Failure(message: "The staged changes changed while Codex was drafting. Generate a new message.")
            }
            draft = message
        } catch is CancellationError {
            return
        } catch {
            if version == generation { self.error = error.localizedDescription }
        }
    }

    func switchBranch(_ branch: String) async {
        guard branch != snapshot.branch, context?.branches.contains(branch) == true else { return }
        await mutate(["switch", "--no-guess", "--no-overwrite-ignore", "--", branch], switchingBranch: true)
    }

    func fetch(from remote: String? = nil) async {
        if let remote, context?.remotes.contains(remote) != true { return }
        await mutate(remote.map { ["fetch", $0] } ?? ["fetch"])
    }

    func pull(rebase: Bool = false) async {
        await mutate(rebase ? ["pull", "--rebase"] : ["pull", "--ff-only"])
    }

    func push() async {
        await mutate(["push"])
    }

    func push(to remote: String) async {
        guard context?.remotes.contains(remote) == true,
              !snapshot.branch.isEmpty, snapshot.branch != "(detached)" else { return }
        await mutate(["push", remote, "HEAD:refs/heads/\(snapshot.branch)"])
    }

    func forcePush() async {
        await mutate(["push", "--force-with-lease"])
    }

    private func mutate(_ args: [String], committedDraft: String? = nil, switchingBranch: Bool = false) async {
        guard let root, !busy else { return }
        busy = true
        error = nil
        let generation = version
        defer { busy = false }
        do {
            _ = try await TerminalGit.run { try TerminalGit.git(args, in: root, readOnly: false) }
            if switchingBranch, generation == version, case .change = inspector {
                inspect(nil)
            }
            if let committedDraft {
                if generation == version && draft == committedDraft { draft = "" }
                if drafts[root] == committedDraft { drafts[root] = "" }
            }
        } catch {
            if generation == version { self.error = error.localizedDescription }
        }
        if generation == version { await refresh(history: !tips.isEmpty) }
    }
}

struct TerminalGitSidebar: View {
    @ObservedObject var model: TerminalGitWorkspace
    @Binding var history: Bool
    @Binding var pinnedRepository: String
    @State private var confirmingForcePush = false
    @State private var confirmingDraftReplacement = false
    @State private var draftToReplace: (root: String, message: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            contextPicker
            if model.root != nil {
                TerminalGitViewPicker(
                    history: $history,
                    changeCount: Set(model.snapshot.changes.map(\.path)).count
                )
                .frame(maxWidth: .infinity)

                if history {
                    Button {
                        model.inspect(.graph)
                    } label: {
                        Label("Open Graph", systemImage: "point.3.connected.trianglepath.dotted")
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .task(id: model.root) { await model.refresh(history: true) }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(model.commits) { commit in
                                Button { model.inspect(.commit(commit)) } label: { commitLabel(commit) }
                                    .buttonStyle(.plain)
                            }
                            if model.hasMore {
                                Button("Load More") { Task { await model.loadHistory() } }
                                    .disabled(model.loadingHistory)
                            }
                            if model.loadingHistory { ProgressView().controlSize(.small) }
                            if model.commits.isEmpty && !model.loadingHistory {
                                Text("No commits").foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    changes
                }
            } else {
                Text("No local Git repository")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("Open a terminal in a Git worktree.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            if let error = model.error {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(4).help(error)
                Button("Dismiss") { model.error = nil }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .confirmationDialog(
            "Force push current branch?",
            isPresented: $confirmingForcePush,
            titleVisibility: .visible
        ) {
            Button("Force Push", role: .destructive) {
                Task { await model.forcePush() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Jat will use --force-with-lease to protect remote commits you have not fetched.")
        }
    }

    private var contextPicker: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) {
                repositoryMenu
                if model.root != nil {
                    Text("/").foregroundStyle(.tertiary).accessibilityHidden(true)
                    branchMenu
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: 5) {
                repositoryMenu
                if model.root != nil { branchMenu }
            }
        }
        .font(.callout)
        .disabled(model.busy)
    }

    private var repositoryMenu: some View {
        let repository = model.context?.repository ?? model.root
        let paths = Set(model.tabRepositories + (model.root.map { [$0] } ?? [])).sorted()
        return Menu {
            Button {
                pinnedRepository = ""
            } label: {
                if pinnedRepository.isEmpty { Label("Follow Terminal", systemImage: "checkmark") }
                else { Text("Follow Terminal") }
            }
            if !paths.isEmpty {
                Divider()
                ForEach(paths, id: \.self) { path in
                    Button {
                        pinnedRepository = path
                    } label: {
                        if model.root == path { Label(path, systemImage: "checkmark") }
                        else { Text(path) }
                    }
                }
            }
            Divider()
            Button("Choose Repository…", action: chooseRepository)
        } label: {
            contextLabel(repository.map(pathName) ?? "Repository", icon: "folder")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel("Repository")
        .help(repository ?? "Choose a Git repository")
    }

    private var branchMenu: some View {
        Menu {
            ForEach(model.context?.branches ?? [], id: \.self) { branch in
                let elsewhere = model.context?.worktrees.contains {
                    !$0.prunable && $0.path != model.root && $0.branch == branch
                } == true
                Button {
                    Task { await model.switchBranch(branch) }
                } label: {
                    if branch == model.snapshot.branch { Label(branch, systemImage: "checkmark") }
                    else { Text(elsewhere ? "\(branch) (checked out elsewhere)" : branch) }
                }
                .disabled(branch == model.snapshot.branch || elsewhere)
            }
            if model.context?.branches.isEmpty != false { Text("No local branches") }
        } label: {
            contextLabel(branchName, icon: "arrow.triangle.branch")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel("Switch Branch")
        .help(branchName)
    }

    private func contextLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(.secondary)
            Text(title).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.down")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func pathName(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    private func chooseRepository() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose Repository"
        panel.directoryURL = model.root.map { URL(fileURLWithPath: $0) }
        panel.begin { result in
            guard result == .OK, let directory = panel.url?.path else { return }
            Task { @MainActor in
                do {
                    guard let root = try await TerminalGit.run({ try TerminalGit.resolve(directory) }) else {
                        model.error = "The selected folder is outside a Git worktree."
                        return
                    }
                    pinnedRepository = root
                } catch {
                    model.error = error.localizedDescription
                }
            }
        }
    }

    private var changes: some View {
        let staged = model.snapshot.changes.filter(\.staged)
        let unstaged = model.snapshot.changes.filter { !$0.staged }
        return VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if staged.isEmpty && unstaged.isEmpty {
                        Text("Working tree clean").foregroundStyle(.secondary)
                    }
                    changeGroup("Staged", staged, action: "Unstage All", staged: true)
                    changeGroup("Unstaged", unstaged, action: "Stage All", staged: false)
                }
            }
            fetchSplitButton
                .frame(maxWidth: .infinity, alignment: .trailing)
            commitComposer(hasStagedChanges: !staged.isEmpty)
        }
    }

    private var branchName: String {
        let branch = model.snapshot.branch
        if branch == "(detached)", let head = model.snapshot.head {
            return "Detached HEAD · \(head.prefix(8))"
        }
        return branch.isEmpty ? "Loading branch…" : branch
    }

    private func commitComposer(hasStagedChanges: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Enter commit message", text: $model.draft, axis: .vertical)
                .accessibilityLabel("Commit message")
                .textFieldStyle(.plain)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(4...7)
                .padding(10)

            HStack {
                Button(action: requestCommitMessage) {
                    if model.generatingCommitMessage {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 14, height: 14)
                    } else {
                        Image(systemName: "sparkles")
                            .frame(width: 14, height: 14)
                    }
                }
                .controlSize(.small)
                .disabled(model.busy || model.generatingCommitMessage || !hasStagedChanges)
                .accessibilityLabel(model.generatingCommitMessage ? "Generating commit message" : "Generate Commit Message")
                .help("Generate a commit message with Codex using the staged diff")

                Spacer()
                Button("Commit Staged") { Task { await model.commit() } }
                    .controlSize(.small)
                    .disabled(model.busy || model.generatingCommitMessage || !hasStagedChanges
                              || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.primary.opacity(0.12))
                .allowsHitTesting(false)
        }
        .alert("Replace your commit message?", isPresented: $confirmingDraftReplacement, presenting: draftToReplace) { draft in
            Button("Generate with Codex") {
                Task { await model.generateCommitMessage(in: draft.root, replacing: draft.message) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Codex will use the staged diff to draft a new message.")
        }
    }

    private func requestCommitMessage() {
        guard let root = model.root else { return }
        let message = model.draft
        if message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Task { await model.generateCommitMessage(in: root, replacing: message) }
        } else {
            draftToReplace = (root, message)
            confirmingDraftReplacement = true
        }
    }

    private var fetchSplitButton: some View {
        HStack(spacing: 0) {
            Button {
                Task { await model.fetch() }
            } label: {
                Label("Fetch", systemImage: "arrow.clockwise")
                    .font(.caption)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.busy)
            .help("Fetch from the configured remote")

            Rectangle()
                .fill(Color.primary.opacity(0.13))
                .frame(width: 1, height: 12)
                .accessibilityHidden(true)

            Menu {
                Button("Fetch", systemImage: "arrow.clockwise") {
                    Task { await model.fetch() }
                }
                .disabled(model.busy)

                Menu("Fetch From") {
                    remoteChoices { remote in
                        Task { await model.fetch(from: remote) }
                    }
                }
                .disabled(model.busy || remotes.isEmpty)

                Divider()

                Button("Pull", systemImage: "arrow.down") {
                    Task { await model.pull() }
                }
                .disabled(model.busy)

                Button("Pull (Rebase)") {
                    Task { await model.pull(rebase: true) }
                }
                .disabled(model.busy)

                Divider()

                Button("Push", systemImage: "arrow.up") {
                    Task { await model.push() }
                }
                .disabled(model.busy)

                Menu("Push To") {
                    remoteChoices { remote in
                        Task { await model.push(to: remote) }
                    }
                }
                .disabled(model.busy || remotes.isEmpty || !model.canPushToRemote)

                Button("Force Push", systemImage: "arrow.up.to.line") {
                    confirmingForcePush = true
                }
                .disabled(model.busy)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .frame(width: 20, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .disabled(model.busy)
            .accessibilityLabel("Fetch, pull, and push actions")
            .help("Fetch, pull, or push")
        }
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 5))
        .overlay {
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(Color.primary.opacity(0.10))
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func remoteChoices(action: @escaping (String) -> Void) -> some View {
        if remotes.isEmpty {
            Button("No remotes configured") {}
                .disabled(true)
        } else {
            ForEach(remotes, id: \.self) { remote in
                Button(remote) { action(remote) }
            }
        }
    }

    private var remotes: [String] {
        model.context?.remotes ?? []
    }

    private func changeGroup(
        _ label: String, _ items: [TerminalGit.Change], action: String, staged: Bool
    ) -> some View {
        Group {
            if !items.isEmpty {
                HStack {
                    Text(label).font(.caption.bold())
                    Spacer(minLength: 0)
                    Button(action) { Task { await model.stageAll(staged: staged) } }
                        .controlSize(.small)
                        .disabled(model.busy)
                }
                ForEach(items) { item in
                    HStack(spacing: 5) {
                        Button {
                            model.inspect(.change(item))
                        } label: {
                            HStack(spacing: 5) {
                                Text(String(item.status))
                                    .monospaced()
                                    .foregroundStyle(statusColor(item.status))
                                Text(item.path).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                if let counts = item.counts {
                                    TerminalGitDiffCounts(additions: counts.additions, deletions: counts.deletions)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(item.path)
                        Button {
                            Task { await model.stage(item) }
                        } label: {
                            Image(systemName: item.staged ? "minus" : "plus")
                        }
                        .buttonStyle(.borderless)
                        .help(item.staged ? "Unstage File" : "Stage File")
                        .disabled(model.busy)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private func statusColor(_ status: Character) -> Color {
        switch status {
        case "A": Color(nsColor: .systemGreen)
        case "D": Color(nsColor: .systemRed)
        case "M", "T": Color(nsColor: .systemBlue)
        case "R", "C": Color(nsColor: .systemTeal)
        case "U": Color(nsColor: .systemOrange)
        default: .secondary
        }
    }

    private func commitLabel(_ commit: TerminalGit.Commit) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(commit.subject).lineLimit(1)
            Text("\(commit.author) · \(commit.date.formatted(.relative(presentation: .named))) · \(commit.id.prefix(8))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

private struct TerminalGitViewPicker: NSViewRepresentable {
    @Binding var history: Bool
    let changeCount: Int

    func makeCoordinator() -> Coordinator { Coordinator(history: $history) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: ["Changes", "History"], trackingMode: .selectOne,
            target: context.coordinator, action: #selector(Coordinator.selectionChanged(_:))
        )
        control.segmentDistribution = .fillEqually
        control.setAccessibilityLabel("Git view")
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.history = $history
        control.setLabel("Changes (\(changeCount))", forSegment: 0)
        control.selectedSegment = history ? 1 : 0
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        let natural = nsView.intrinsicContentSize
        return CGSize(width: proposal.width ?? natural.width, height: natural.height)
    }

    final class Coordinator: NSObject {
        var history: Binding<Bool>

        init(history: Binding<Bool>) { self.history = history }

        @objc func selectionChanged(_ control: NSSegmentedControl) {
            history.wrappedValue = control.selectedSegment == 1
        }
    }
}
