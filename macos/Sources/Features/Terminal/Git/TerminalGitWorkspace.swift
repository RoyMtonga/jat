import SwiftUI
import UniformTypeIdentifiers
import os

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
    @Published private(set) var branchCommits: [TerminalGit.Commit] = []
    @Published private(set) var branchHasMore = false
    @Published private(set) var loadingBranchHistory = false
    @Published private(set) var branchHistoryError: String?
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
    @Published private var running: [String: String] = [:]
    @Published private var notices: [String: TerminalGitNotice] = [:]
    @Published var showingOutput = false
    @Published var error: String?
    @Published var composerError: String?
    @Published private(set) var refreshError: String?
    @Published private(set) var historyError: String?

    struct Authentication: Identifiable {
        let id = UUID()
        let commandID: UUID
        let command: String
        let request: TerminalGitAskPass.Request
    }

    @Published private(set) var authentication: Authentication?
    private var activeCredentialCommands: Set<UUID> = []

    func cancelAuthentication() {
        authentication?.request.cancel()
        authentication = nil
    }

    var activeOperation: String? { root.flatMap { running[$0] } }
    var busy: Bool { activeOperation != nil }
    var notice: TerminalGitNotice? { root.flatMap { notices[$0] } }

    func dismissNotice() {
        if let root { notices[root] = nil }
    }

    private var drafts: [String: String] = [:]
    private var tips: [TerminalGit.Ref] = []
    private var lanes = TerminalGit.GraphLanes()
    private var version = 0
    private var historyVersion = 0
    private var branchHistoryVersion = 0
    private var inspection: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var highlightTask: Task<Void, Never>?
    private var highlightSource: TerminalGit.HighlightSource?
    private var visibleDiffFiles: [Int] = []
    private var highlightedFiles: Set<Int> = []
    private var knownTabDirectories: Set<String>?
    private var discoveryTime: ContinuousClock.Instant?
    private var refreshTask: Task<Void, Never>?
    private var refreshPending = false
    private var countsTask: Task<Void, Never>?
    private var contextTask: Task<Void, Never>?
    private var contextTime: ContinuousClock.Instant?
    private var graphTask: Task<Void, Never>?
    private var statusVersion = 0
    private var wantsBranchHistory = false

    private struct CachedRepository {
        let snapshot: TerminalGit.Snapshot
        let context: TerminalGit.Context?
        let firstPage: [TerminalGit.Commit]
        let hasMore: Bool
        let time: ContinuousClock.Instant
    }

    private var cachedRepositories: [String: CachedRepository] = [:]
    private var resolvedDirectories: [String: (root: String, expires: ContinuousClock.Instant)] = [:]

    var selectedHistoryCommitID: String? {
        switch inspector {
        case .commit(let commit): return commit.id
        case .graph: return graphCommit?.id
        case .change, nil: return nil
        }
    }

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
        guard directories != knownTabDirectories ||
                discoveryTime.map({ $0.duration(to: .now) >= .seconds(20) }) != false else { return }
        do {
            let resolved = try await TerminalGit.run(background: true) {
                var result: [String: String] = [:]
                for path in directories {
                    try TerminalGit.checkReadCancellation()
                    result[path] = try? TerminalGit.resolve(path)
                }
                return result
            }
            try Task.checkCancellation()
            knownTabDirectories = directories
            discoveryTime = .now
            for (path, root) in resolved { rememberResolution(path, root: root) }
            let repositories = Set(resolved.values).sorted()
            if tabRepositories != repositories { tabRepositories = repositories }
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
                resolved = try await resolveRepository(context)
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

    func open(_ directory: String?, pinned: String?, history: Bool) async {
        let interval = TerminalGit.timing.beginInterval("Open repository")
        defer { TerminalGit.timing.endInterval("Open repository", interval) }
        await follow(directory, pinned: pinned)
        if !Task.isCancelled { await refresh(history: history) }
    }

    func watchRepository(isVisible: @escaping @MainActor () -> Bool) async {
        guard let root, !Task.isCancelled else { return }
        let paths = try? await TerminalGit.run(background: true) {
            var paths = Set([root])
            for flag in ["--absolute-git-dir", "--git-common-dir"] {
                let data = try TerminalGit.git(["rev-parse", "--path-format=absolute", flag], in: root)
                let path = String(decoding: data, as: UTF8.self)
                paths.insert(path.hasSuffix("\n") ? String(path.dropLast()) : path)
            }
            return paths.sorted()
        }
        guard self.root == root, !Task.isCancelled else { return }
        let watcher = paths.flatMap(TerminalGitFileWatcher.init(paths:))
        await withTaskGroup(of: Void.self) { group in
            if let watcher {
                let changes = watcher.changes
                group.addTask { @MainActor [weak self] in
                    for await _ in changes {
                        guard let self, self.root == root, !Task.isCancelled else { return }
                        guard isVisible() else { continue }
                        self.contextTime = nil
                        await self.refresh(history: self.wantsBranchHistory)
                    }
                }
            }
            let interval: Duration = watcher == nil ? .seconds(5) : .seconds(30)
            while !Task.isCancelled, self.root == root {
                do { try await Task.sleep(for: interval) } catch { break }
                if isVisible() { await refresh(history: wantsBranchHistory) }
            }
            group.cancelAll()
        }
        withExtendedLifetime(watcher) {}
    }

    func resolveRepository(_ path: String) async throws -> String? {
        if let cached = resolvedDirectories[path], cached.expires > .now { return cached.root }
        let root = try await TerminalGit.run { try TerminalGit.resolve(path) }
        if let root { rememberResolution(path, root: root) }
        return root
    }

    private func rememberResolution(_ path: String, root: String) {
        let expires = ContinuousClock.now.advanced(by: .seconds(20))
        if resolvedDirectories.count >= 128 { resolvedDirectories = resolvedDirectories.filter { $0.value.expires > .now } }
        if resolvedDirectories.count >= 128 { resolvedDirectories.removeAll(keepingCapacity: true) }
        resolvedDirectories[path] = (root, expires)
        resolvedDirectories[root] = (root, expires)
    }

    private func cacheCurrentRepository() {
        guard let root, !snapshot.branch.isEmpty else { return }
        cachedRepositories[root] = .init(
            snapshot: snapshot, context: context, firstPage: Array(branchCommits.prefix(TerminalGit.pageSize)),
            hasMore: branchHasMore || branchCommits.count > TerminalGit.pageSize, time: .now
        )
        if cachedRepositories.count > 20,
           let oldest = cachedRepositories.min(by: { $0.value.time < $1.value.time })?.key {
            cachedRepositories.removeValue(forKey: oldest)
        }
    }

    private func setRoot(_ next: String?) {
        guard root != next else { return }
        cancelAuthentication()
        if let root { drafts[root] = draft }
        cacheCurrentRepository()
        cancelRepositoryReads()
        root = next
        draft = next.flatMap { drafts[$0] } ?? ""
        version += 1
        resetGraph()
        resetBranchHistory()
        let cached = next.flatMap { cachedRepositories[$0] }
        snapshot = cached?.snapshot ?? .init()
        context = cached?.context
        branchCommits = cached?.firstPage ?? []
        branchHasMore = cached?.hasMore ?? false
        contextTime = nil
        inspect(nil)
        showingOutput = false
        error = nil
        composerError = nil
        refreshError = nil
        historyError = nil
    }

    private func cancelRepositoryReads() {
        statusVersion += 1
        refreshTask?.cancel()
        refreshTask = nil
        refreshPending = false
        countsTask?.cancel()
        countsTask = nil
        contextTask?.cancel()
        contextTask = nil
        graphTask?.cancel()
        graphTask = nil
    }

    private func resetGraph() {
        historyVersion += 1
        tips = []
        refs = [:]
        commits = []
        graph = []
        lanes = .init()
        hasMore = false
        loadingHistory = false
        historyError = nil
    }

    private func resetBranchHistory() {
        branchHistoryVersion += 1
        branchCommits = []
        branchHasMore = false
        loadingBranchHistory = false
        branchHistoryError = nil
    }

    private func updateSnapshot(_ next: TerminalGit.Snapshot) {
        if snapshot.head != next.head { resetBranchHistory() }
        var next = next
        // Keep the last counts visible while refreshing the same working-tree rows.
        if snapshot.head == next.head, snapshot.branch == next.branch {
            let previous = Dictionary(snapshot.changes.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            for index in next.changes.indices {
                let row = next.changes[index]
                if let old = previous[row.id], old.status == row.status, old.previousPath == row.previousPath {
                    next.changes[index].counts = old.counts
                }
            }
        }
        if snapshot != next { snapshot = next }
    }

    func refresh(history: Bool) async {
        wantsBranchHistory = history
        guard let root, !busy else { return }
        if let refreshTask {
            refreshPending = true
            return await refreshTask.value
        }
        statusVersion += 1
        let request = statusVersion
        let task = Task {
            defer { if statusVersion == request { refreshTask = nil } }
            repeat {
                refreshPending = false
                do {
                    let status = try await TerminalGit.run { try TerminalGit.status(root) }
                    guard statusVersion == request, !Task.isCancelled else { return }
                    if refreshError != nil { refreshError = nil }
                    updateSnapshot(status)
                    JatPerformance.event("Git status visible")
                    if !refreshPending { enrichStatus(status, in: root) }
                } catch is CancellationError {
                    return
                } catch {
                    guard statusVersion == request else { return }
                    refreshError = error.localizedDescription
                    refreshContext(in: root)
                }
            } while refreshPending
        }
        refreshTask = task
        await task.value
    }

    func showBranchHistory(_ visible: Bool) {
        wantsBranchHistory = visible
        if visible, branchCommits.isEmpty, branchHistoryError == nil {
            Task { await loadBranchHistory() }
        }
    }

    private func enrichStatus(_ status: TerminalGit.Snapshot, in root: String) {
        refreshLineCounts(status, in: root)
        refreshContext(in: root)
        if wantsBranchHistory { showBranchHistory(true) }
        refreshGraph()
    }

    private func refreshLineCounts(_ status: TerminalGit.Snapshot, in root: String) {
        countsTask?.cancel()
        countsTask = nil
        guard status.changes.contains(where: { $0.status != "?" }) else { return }
        countsTask = Task {
            defer {
                if !Task.isCancelled {
                    countsTask = nil
                }
            }
            let counted = try? await TerminalGit.run(background: true) { try TerminalGit.withLineCounts(status, in: root) }
            guard let counted, !Task.isCancelled else { return }
            if snapshot != counted { snapshot = counted }
        }
    }

    private func refreshContext(in root: String) {
        guard contextTask == nil, contextTime.map({ $0.duration(to: .now) >= .seconds(10) }) != false else { return }
        contextTask = Task {
            defer { if !Task.isCancelled { contextTask = nil } }
            guard let result = try? await TerminalGit.run(background: true, { try TerminalGit.context(root) }),
                  !Task.isCancelled else { return }
            contextTime = .now
            if context != result { context = result }
        }
    }

    private func refreshGraph() {
        guard let root, !busy, inspector == .graph || fromGraph, graphTask == nil else { return }
        let head = snapshot.head
        graphTask = Task {
            defer { if !Task.isCancelled { graphTask = nil } }
            do {
                let result = try await TerminalGit.run(background: true) { try TerminalGit.refs(root, head: head) }
                guard !Task.isCancelled, snapshot.head == head else { return }
                if result != tips {
                    resetGraph()
                    tips = result
                    refs = Dictionary(grouping: tips, by: \.id).mapValues { $0.map(\.name) }
                }
                if commits.isEmpty { await loadHistory() }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { historyError = error.localizedDescription }
            }
        }
    }

    func loadBranchHistory() async {
        guard let root, let head = snapshot.head, !loadingBranchHistory,
              branchCommits.isEmpty || branchHasMore else { return }
        let generation = branchHistoryVersion
        let offset = branchCommits.count
        branchHistoryError = nil
        loadingBranchHistory = true
        defer { if generation == branchHistoryVersion { loadingBranchHistory = false } }
        do {
            let result = try await TerminalGit.run {
                try TerminalGit.history(root, refs: [.init(id: head, name: "HEAD")], offset: offset)
            }
            guard generation == branchHistoryVersion else { return }
            branchCommits.append(contentsOf: result.prefix(TerminalGit.pageSize))
            branchHasMore = result.count > TerminalGit.pageSize
        } catch is CancellationError {
        } catch {
            if generation == branchHistoryVersion { branchHistoryError = error.localizedDescription }
        }
    }

    func loadHistory() async {
        guard let root, !tips.isEmpty, !loadingHistory, commits.isEmpty || hasMore else { return }
        let generation = historyVersion
        let offset = commits.count
        let refs = tips
        historyError = nil
        loadingHistory = true
        defer { if generation == historyVersion { loadingHistory = false } }
        do {
            let result = try await TerminalGit.run(background: true) { try TerminalGit.history(root, refs: refs, offset: offset) }
            guard generation == historyVersion else { return }
            let page = result.prefix(TerminalGit.pageSize)
            graph.append(contentsOf: page.map { lanes.append($0) })
            commits.append(contentsOf: page)
            hasMore = result.count > page.count
        } catch is CancellationError {
        } catch {
            if generation == historyVersion { historyError = error.localizedDescription }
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
        showingOutput = false
        fromGraph = returningToGraph
        jumpPath = path
        inspection?.cancel()
        highlightTask?.cancel()
        highlightTask = nil
        highlightSource = nil
        visibleDiffFiles = []
        highlightedFiles = []
        inspector = selection
        diff = nil
        diffError = nil
        if selection == .graph { refreshGraph() }
        guard let root, let selection, selection != .graph else { return }
        inspection = Task {
            let interval = TerminalGit.timing.beginInterval("Load first diff")
            defer { TerminalGit.timing.endInterval("Load first diff", interval) }
            do {
                let (patch, source) = try await TerminalGit.run {
                    switch selection {
                    case .change(let item):
                        let raw = try TerminalGit.changeDiff(item, in: root)
                        return (TerminalGitPatch(raw, path: item.path),
                                TerminalGit.HighlightSource(before: item.staged ? "HEAD" : "",
                                                            after: item.staged ? "" : nil, workingTree: !item.staged))
                    case .commit(let commit):
                        let raw = try TerminalGit.commitDiff(commit, in: root, path: nil)
                        return (TerminalGitPatch(raw),
                                TerminalGit.HighlightSource(before: commit.parents.first, after: commit.id, workingTree: false))
                    case .graph:
                        throw CancellationError()
                    }
                }
                guard !Task.isCancelled else { return }
                highlightSource = source
                diff = patch
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                diffError = error.localizedDescription
            }
        }
    }

    func setDiffFileVisible(_ id: Int, _ visible: Bool) {
        visibleDiffFiles.removeAll { $0 == id }
        if visible { visibleDiffFiles.append(id) }
        guard visible, !highlightedFiles.contains(id), highlightTask == nil,
              let root, let source = highlightSource else { return }
        highlightTask = Task {
            defer { if !Task.isCancelled { highlightTask = nil } }
            // Collect the file sections that appeared in the same layout pass.
            try? await Task.sleep(for: .milliseconds(16))
            while !Task.isCancelled, let patch = diff {
                let ids = Set(visibleDiffFiles.lazy.filter { !self.highlightedFiles.contains($0) }
                    .prefix(TerminalGit.highlightBatchSize))
                guard !ids.isEmpty else { return }
                let files = patch.files.filter { ids.contains($0.id) }
                highlightedFiles.formUnion(ids)
                guard let result = try? await TerminalGit.run(background: true, {
                    try TerminalGit.highlightFiles(files, source: source, in: root)
                }), !Task.isCancelled, var current = diff else { continue }
                let byID = Dictionary(uniqueKeysWithValues: result.map { ($0.id, $0) })
                for index in current.files.indices {
                    if let file = byID[current.files[index].id] { current.files[index] = file }
                }
                diff = current
            }
        }
    }

    func stage(_ change: TerminalGit.Change) async {
        let paths = [change.path] + (change.previousPath.map { [$0] } ?? [])
        if change.staged {
            await mutate("Unstage", unstage(paths), target: change.path)
        } else {
            await mutate("Stage", ["add", "-A", "--"] + paths, target: change.path)
        }
    }

    func stageAll(staged: Bool) async {
        guard snapshot.conflicts.isEmpty else { return }
        await mutate(staged ? "Unstage All" : "Stage All", staged ? unstage(["."]) : ["add", "-A", "--", "."])
    }

    private func unstage(_ paths: [String]) -> [String] {
        let args = snapshot.head == nil ? ["rm", "--cached", "-r", "-f"] : ["reset", "-q", "HEAD"]
        return args + ["--"] + paths
    }

    func commit() async {
        let message = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, snapshot.operation == nil, snapshot.conflicts.isEmpty,
              snapshot.changes.contains(where: \.staged) else { return }
        await mutate("Commit", ["commit", "-m", message], committedDraft: draft)
    }

    func generateCommitMessage(in requestedRoot: String, replacing originalDraft: String) async {
        guard root == requestedRoot, draft == originalDraft, !busy, !generatingCommitMessage else { return }
        let generation = version
        generatingCommitMessage = true
        composerError = nil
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
            if version == generation { composerError = error.localizedDescription }
        }
    }

    func switchBranch(_ branch: String) async {
        guard canPull, branch != snapshot.branch, context?.branches.contains(branch) == true else { return }
        await mutate("Switch Branch", ["switch", "--no-guess", "--no-overwrite-ignore", "--", branch], target: branch)
    }

    private var lastFetchRemote: [String: String] = [:]

    func fetch(from remote: String? = nil) async {
        guard let root, !busy else { return }
        if context?.remotes.isEmpty == true {
            notices[root] = .init("This repository has no Git remotes.", recovery: .terminal)
            return
        }
        if let remote, context?.remotes.contains(remote) != true { return }
        lastFetchRemote[root] = remote
        await mutate("Fetch", remote.map { ["fetch", "--", $0] } ?? ["fetch"], target: remote, remote: true)
    }

    func retryFetch() async {
        guard let root else { return }
        await fetch(from: lastFetchRemote[root])
    }

    var canPull: Bool { snapshot.operation == nil && snapshot.conflicts.isEmpty }

    var canRebase: Bool {
        canPull && snapshot.upstream != nil && snapshot.changes.allSatisfy { $0.status == "?" }
    }

    func pull(rebase: Bool = false) async {
        guard canPull else { return }
        let action = rebase ? "Pull (Rebase)" : "Pull"
        await mutate(action, rebase ? ["pull", "--rebase"] : ["pull", "--ff-only"],
                     target: snapshot.upstream, remote: true)
    }

    func push() async {
        await mutate("Push", ["push", "--porcelain"], remote: true)
    }

    func push(to remote: String, publish: Bool = false) async {
        guard context?.remotes.contains(remote) == true, canPushToRemote,
              let head = snapshot.head else { return }
        let ref = "refs/heads/\(snapshot.branch)"
        let flags = publish ? ["--set-upstream"] : []
        await mutate(publish ? "Publish Branch" : "Push",
                     ["push", "--porcelain"] + flags + ["--", remote, "\(ref):\(ref)"],
                     target: "\(remote)/\(snapshot.branch)", remote: true) { root in
            let state = try TerminalGit.snapshot(root)
            guard state.head == head, "refs/heads/" + state.branch == ref,
                  !publish || state.upstream == nil else {
                throw TerminalGit.Failure(message: "The branch or its upstream changed. Review the target and try again.")
            }
        }
    }

    func prepareForcePush() async -> TerminalGit.PushTarget? {
        guard let root, !busy else { return nil }
        do {
            let target = try await TerminalGit.run { try TerminalGit.forcePushTarget(in: root) }
            guard self.root == root else { return nil }
            if target == nil {
                notices[root] = .init("Force Push needs a fetched upstream branch.", recovery: .fetch)
            }
            return target
        } catch {
            if self.root == root { notices[root] = .init(error.localizedDescription) }
            return nil
        }
    }

    func forcePush(_ target: TerminalGit.PushTarget, in requestedRoot: String) async {
        guard root == requestedRoot, let expected = target.expectedRemoteHead else { return }
        await mutate("Force Push", [
            "push", "--porcelain", "--no-follow-tags", "--force-with-lease=\(target.branchRef):\(expected)",
            "--", target.remote, "\(target.localHead):\(target.branchRef)"
        ], target: "\(target.remote)/\(target.branch)", remote: true) { root in
            guard try TerminalGit.forcePushTarget(in: root) == target else {
                throw TerminalGit.Failure(message: "The force-push target changed. Review it and confirm again.")
            }
        }
    }

    struct RecoveryTarget {
        let root: String
        let operation: TerminalGit.OperationState
        let head: String?
    }

    var recoveryTarget: RecoveryTarget? {
        guard let root, let operation = snapshot.operation else { return nil }
        return .init(root: root, operation: operation, head: snapshot.head)
    }

    func recover(_ target: RecoveryTarget, abort: Bool) async {
        guard root == target.root else { return }
        // Keep the prepared message when continuing without an interactive editor.
        let args = abort ? [target.operation.kind.rawValue, "--abort"]
            : ["-c", "core.editor=/usr/bin/true", target.operation.kind.rawValue, "--continue"]
        await mutate("\(abort ? "Abort" : "Continue") \(target.operation.kind.title)", args) { root in
            let state = try TerminalGit.snapshot(root)
            guard state.operation == target.operation, state.head == target.head else {
                throw TerminalGit.Failure(message: "The operation changed. Review its current state and try again.")
            }
            guard abort || state.conflicts.isEmpty else {
                throw TerminalGit.Failure(message: "Resolve and stage all conflicted files before continuing.")
            }
        }
    }

    private func mutate(
        _ action: String, _ args: [String], target: String? = nil, remote: Bool = false,
        committedDraft: String? = nil, validate: @escaping @Sendable (String) throws -> Void = { _ in }
    ) async {
        guard let root, !busy else { return }
        cancelRepositoryReads()
        let target = target ?? (snapshot.branch.isEmpty ? root : snapshot.branch)
        running[root] = "\(action) · \(TerminalGit.CommandResult.redact(target))"
        notices[root] = nil
        if action == "Commit" { composerError = nil }
        let output = TerminalGitOutput.shared
        let id = output.start(action: action, target: target, root: root, arguments: args)
        if remote { activeCredentialCommands.insert(id) }
        var updatedStatus: TerminalGit.Snapshot?
        var branchSwitchRefresh: OSSignpostIntervalState?
        do {
            let (result, state, switchInterval) = try await TerminalGit.runWrite(in: root) { [weak self] in
                try validate(root)
                let askPass: TerminalGitAskPass?
                if remote {
                    askPass = try TerminalGitAskPass { [weak self] request in
                        Task { @MainActor [weak self] in
                            guard let self, self.root == root, self.activeCredentialCommands.contains(id) else {
                                request.cancel()
                                return
                            }
                            let command = TerminalGit.CommandResult.redact((["git"] + args).joined(separator: " "))
                            self.authentication = .init(commandID: id, command: command, request: request)
                        }
                    }
                } else {
                    askPass = nil
                }
                defer { askPass?.finish() }
                let result = try TerminalGit.command(args, in: root, readOnly: false,
                                                     timeout: remote ? 120 : 60, outputLimit: 64 * 1024,
                                                     askPass: askPass)
                let interval = action == "Switch Branch" && result.succeeded
                    ? TerminalGit.timing.beginInterval("Refresh after branch switch") : nil
                let state = interval == nil ? try? TerminalGit.status(root) : nil
                return (result, state, interval)
            }
            output.finish(id, in: root, result: result)
            updatedStatus = state
            if self.root == root, let state { updateSnapshot(state) }
            branchSwitchRefresh = switchInterval
            if self.root == root, switchInterval != nil {
                updateSnapshot(.init(branch: target))
            }
            if result.succeeded {
                if action == "Switch Branch", self.root == root, case .change = inspector { inspect(nil) }
                if let committedDraft {
                    if self.root == root && draft == committedDraft { draft = "" }
                    if drafts[root] == committedDraft { drafts[root] = "" }
                }
                let message = successNotice(action, result: result, state: state, target: target)
                notices[root] = message
                Task {
                    try? await Task.sleep(for: .seconds(5))
                    if notices[root]?.id == message.id { notices[root] = nil }
                }
            } else if result.cancelled {
                notices[root] = .init("Git sign-in canceled.")
            } else {
                notices[root] = .failure(action: action, result: result, snapshot: state)
            }
        } catch {
            let description = TerminalGit.CommandResult.redact(error.localizedDescription)
            output.finish(id, in: root, result: nil, error: description)
            notices[root] = .init(description)
        }
        running[root] = nil
        activeCredentialCommands.remove(id)
        if authentication?.commandID == id { authentication = nil }
        cachedRepositories.removeValue(forKey: root)
        defer {
            if let branchSwitchRefresh {
                TerminalGit.timing.endInterval("Refresh after branch switch", branchSwitchRefresh)
            }
        }
        guard self.root == root else { return }
        contextTime = nil
        if let updatedStatus {
            enrichStatus(updatedStatus, in: root)
        } else if branchSwitchRefresh != nil {
            await refresh(history: wantsBranchHistory)
        } else {
            let history = wantsBranchHistory
            Task { await refresh(history: history) }
        }
    }

    private func successNotice(
        _ action: String, result: TerminalGit.CommandResult, state: TerminalGit.Snapshot?, target: String
    ) -> TerminalGitNotice {
        let log = String(decoding: result.stdout, as: UTF8.self).lowercased()
        let message: String
        if state?.operation != nil && action.hasPrefix("Continue") {
            message = "Git is still in progress. Review the current state."
        } else if log.contains("already up to date") || log.contains("[up to date]") {
            message = "Already up to date."
        } else {
            switch action {
            case "Fetch": message = "Fetch complete."
            case "Pull", "Pull (Rebase)": message = "Pull complete."
            case "Push", "Force Push": message = "Push complete."
            case "Publish Branch": message = "Branch published."
            case "Commit": message = "Committed staged changes."
            case "Switch Branch": message = "Switched to \(target)."
            default: message = "\(action) complete."
            }
        }
        return .init(message, failed: false)
    }
}

struct TerminalGitSidebar: View {
    @ObservedObject var model: TerminalGitWorkspace
    @Binding var history: Bool
    @Binding var pinnedRepository: String
    @AppStorage("SidebarRecentRepositories", store: UserDefaults.ghostty)
    private var recentRepositoryData = Data()
    @State private var showingRepositoryPicker = false
    let openTerminal: (String?) -> Void
    @State private var forceConfirmation: (root: String, target: TerminalGit.PushTarget)?
    @State private var confirmingForcePush = false
    @State private var abortConfirmation: TerminalGitWorkspace.RecoveryTarget?
    @State private var confirmingAbort = false
    let requestPublish: () -> Void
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

                if model.recoveryTarget != nil || !model.snapshot.conflicts.isEmpty {
                    recoveryBanner
                }

                if history {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(model.branchCommits) { commit in
                                let selected = model.selectedHistoryCommitID == commit.id
                                Button { model.inspect(.commit(commit)) } label: {
                                    commitLabel(commit)
                                        .padding(.horizontal, 7)
                                        .background(selected ? Color.accentColor.opacity(0.22) : .clear,
                                                    in: RoundedRectangle(cornerRadius: 6))
                                        .contentShape(Rectangle())
                                }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                            if model.branchHasMore {
                                Button("Load More") { Task { await model.loadBranchHistory() } }
                                    .disabled(model.loadingBranchHistory)
                            }
                            if model.loadingBranchHistory || (model.snapshot.branch.isEmpty && model.refreshError == nil) {
                                ProgressView().controlSize(.small)
                            } else if model.branchCommits.isEmpty && model.refreshError == nil && model.branchHistoryError == nil {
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
        }
        .onAppear { rememberRepository(model.root) }
        .onChange(of: model.root) { root in rememberRepository(root) }
        .confirmationDialog("Force push?", isPresented: $confirmingForcePush,
                            titleVisibility: .visible, presenting: forceConfirmation) { confirmation in
            Button("Force Push", role: .destructive) {
                Task { await model.forcePush(confirmation.target, in: confirmation.root) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            let target = TerminalGit.CommandResult.redact("\(confirmation.target.remote)/\(confirmation.target.branch)")
            Text("Rewrite \(target) with the local branch history? Git will check that the remote tip hasn’t changed.")
        }
    }

    private var recoveryBanner: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let target = model.recoveryTarget {
                Label("\(target.operation.kind.title) in progress", systemImage: "exclamationmark.triangle")
                    .font(.callout.weight(.semibold))
                if !model.snapshot.conflicts.isEmpty {
                    Text("Resolve and stage \(model.snapshot.conflicts.count) conflicted files.")
                        .font(.caption).foregroundStyle(.secondary)
                    if history { Button("Show Conflicts") { history = false } }
                }
                HStack {
                    Button("Continue") { Task { await model.recover(target, abort: false) } }
                        .disabled(model.busy || !model.snapshot.conflicts.isEmpty)
                    Button("Abort…") {
                        abortConfirmation = target
                        confirmingAbort = true
                    }
                    .disabled(model.busy)
                }
            } else {
                Label("Unresolved conflicts", systemImage: "exclamationmark.triangle").font(.callout.weight(.semibold))
                if history { Button("Show Conflicts") { history = false } }
            }
        }
        .controlSize(.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(nsColor: .systemOrange).opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        .confirmationDialog("Abort Git operation?", isPresented: $confirmingAbort,
                            titleVisibility: .visible, presenting: abortConfirmation) { target in
            Button("Abort \(target.operation.kind.title)", role: .destructive) {
                Task { await model.recover(target, abort: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Aborting discards conflict resolution work for this operation.")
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
        .popover(isPresented: $showingRepositoryPicker, arrowEdge: .top) {
            TerminalGitRepositoryPicker(
                open: model.tabRepositories,
                recent: recentRepositories,
                selectedPath: model.root,
                followsTerminal: pinnedRepository.isEmpty,
                select: selectRepository,
                follow: {
                    showingRepositoryPicker = false
                    pinnedRepository = ""
                },
                choose: {
                    showingRepositoryPicker = false
                    chooseRepository()
                }
            )
        }
    }

    private var repositoryMenu: some View {
        let repository = model.context?.repository ?? model.root
        return Button {
            showingRepositoryPicker.toggle()
        } label: {
            contextLabel(repository.map(pathName) ?? "Repository", icon: "folder")
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Repository")
        .accessibilityValue(repository.map(pathName) ?? "")
        .help(repository ?? "Choose a Git repository")
    }

    private var recentRepositories: [String] {
        (try? JSONDecoder().decode([String].self, from: recentRepositoryData)) ?? []
    }

    private func rememberRepository(_ root: String?) {
        guard let root, recentRepositories.first != root else { return }
        let ordered = Array(([root] + recentRepositories.filter { $0 != root }).prefix(20))
        if let data = try? JSONEncoder().encode(ordered) { recentRepositoryData = data }
    }

    private func selectRepository(_ path: String) {
        showingRepositoryPicker = false
        Task {
            do {
                guard let root = try await model.resolveRepository(path) else {
                    model.error = "This folder is no longer a Git repository. Choose a different folder."
                    return
                }
                pinnedRepository = root
                rememberRepository(root)
            } catch {
                model.error = TerminalGit.CommandResult.redact(error.localizedDescription)
            }
        }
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
                    guard let root = try await model.resolveRepository(directory) else {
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
                    if model.snapshot.branch.isEmpty {
                        if model.refreshError == nil { ProgressView().controlSize(.small) }
                    } else if staged.isEmpty && unstaged.isEmpty {
                        Text("Working tree clean").foregroundStyle(.secondary)
                    }
                    if let root = model.root, !model.snapshot.conflicts.isEmpty {
                        conflicts(root: root, changes: unstaged.filter { $0.status == "U" })
                    }
                    changeGroup("Staged", staged, action: "Unstage All", staged: true)
                    changeGroup("Unstaged", unstaged.filter { $0.status != "U" }, action: "Stage All", staged: false)
                }
            }
            remoteSplitButton
                .frame(maxWidth: .infinity, alignment: .trailing)
            commitComposer(hasStagedChanges: !staged.isEmpty)
        }
    }

    private func conflicts(root: String, changes: [TerminalGit.Change]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Conflicts (\(changes.count))").font(.caption.bold())
            ForEach(changes) { change in
                HStack {
                    Button {
                        openConflict(change.path, in: root)
                    } label: {
                        Label(change.path, systemImage: "exclamationmark.triangle")
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.plain)
                    .help("Open \(change.path) in your editor")
                    Spacer(minLength: 4)
                    Button("Stage") { Task { await model.stage(change) } }
                        .controlSize(.small).disabled(model.busy)
                }
            }
        }
    }

    private func openConflict(_ path: String, in root: String) {
        let file = URL(fileURLWithPath: root, isDirectory: true)
            .appendingPathComponent(path).resolvingSymlinksInPath()
        let workspace = NSWorkspace.shared
        guard file.path.hasPrefix(root + "/"),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let editor = workspace.urlForApplication(toOpen: UTType.plainText) else {
            model.error = "Couldn’t open \(path) in the text editor. Review it in a terminal."
            return
        }
        workspace.open([file], withApplicationAt: editor, configuration: .init()) { _, error in
            guard error != nil else { return }
            Task { @MainActor in
                guard model.root == root else { return }
                model.error = "Couldn’t open \(path) in the text editor. Review it in a terminal."
            }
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
        let canCommit = !model.busy && !model.generatingCommitMessage && model.canPull && hasStagedChanges
            && !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return TerminalGitGlassSurface(cornerRadius: 18, interactive: true) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Write a commit message…", text: $model.draft, axis: .vertical)
                    .accessibilityLabel("Commit message")
                    .textFieldStyle(.plain)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(3...6)
                    .frame(maxWidth: .infinity, minHeight: 76, alignment: .topLeading)
                    .padding(.horizontal, 13)
                    .padding(.top, 12)

                HStack(spacing: 8) {
                    Button(action: requestCommitMessage) {
                        HStack(spacing: 7) {
                            if model.generatingCommitMessage {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text(model.generatingCommitMessage ? "Generating…" : "Generate with Codex")
                        }
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 32)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.busy || model.generatingCommitMessage || !model.canPull || !hasStagedChanges)
                    .accessibilityLabel(model.generatingCommitMessage ? "Generating commit message" : "Generate commit message with Codex")
                    .help("Generate a commit message with Codex using the staged diff")

                    Spacer(minLength: 6)

                    if !hasStagedChanges {
                        Text("Stage changes to commit")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    commitSendButton(enabled: canCommit)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
            .frame(maxWidth: .infinity)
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

    @ViewBuilder
    private func commitSendButton(enabled: Bool) -> some View {
        let button = Button {
            Task { await model.commit() }
        } label: {
            Image(systemName: "arrow.up")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? Color.primary : Color.secondary)
        .disabled(!enabled)
        .accessibilityLabel("Commit staged changes")
        .help("Commit staged changes")

        if #available(macOS 26.0, *) {
            button.glassEffect(.regular.interactive(), in: Circle())
        } else {
            button
                .background(.regularMaterial, in: Circle())
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.12)) }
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

    private enum RemotePrimaryAction {
        case fetch, publish, pull(behind: Int, ahead: Int), push(Int)

        var title: String {
            switch self {
            case .fetch: "Fetch"
            case .publish: "Publish…"
            case .pull(let behind, _): "\(behind.formatted()) Pull"
            case .push(let count): "\(count.formatted()) Push"
            }
        }

        var icon: String {
            switch self {
            case .fetch: "arrow.clockwise"
            case .publish, .push: "arrow.up"
            case .pull: "arrow.down"
            }
        }
    }

    private var remotePrimaryAction: RemotePrimaryAction {
        let branch = model.snapshot
        guard model.refreshError == nil, model.canPull, model.canPushToRemote,
              branch.head != nil, !remotes.isEmpty else { return .fetch }
        guard branch.upstream != nil else { return .publish }
        guard let ahead = branch.ahead, let behind = branch.behind else { return .fetch }
        if ahead > 0 && behind == 0 { return .push(ahead) }
        if behind > 0 { return .pull(behind: behind, ahead: ahead) }
        return .fetch
    }

    private func remoteActionHelp(_ action: RemotePrimaryAction) -> String {
        switch action {
        case .fetch:
            if let ahead = model.snapshot.ahead, let behind = model.snapshot.behind, ahead > 0, behind > 0 {
                return "Branches have diverged. Fetch updates or choose how to reconcile them from the menu."
            }
            return "Fetch from the configured remote"
        case .publish: return "Choose a remote and set the branch’s upstream"
        case .pull(let behind, let ahead):
            if ahead > 0 {
                return "Pull · \(behind.formatted()) behind and \(ahead.formatted()) ahead of upstream. Use Pull (Rebase) from the menu to reconcile diverged branches."
            }
            return "Pull · \(behind.formatted()) behind upstream"
        case .push(let count): return "Push · \(count.formatted()) ahead of upstream"
        }
    }

    private var remoteSplitButton: some View {
        let action = remotePrimaryAction
        return HStack(spacing: 0) {
            Button {
                switch action {
                case .fetch: Task { await model.fetch() }
                case .publish: requestPublish()
                case .pull: Task { await model.pull() }
                case .push: Task { await model.push() }
                }
            } label: {
                remoteActionLabel(action)
                    .font(.caption)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.busy)
            .help(remoteActionHelp(action))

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
                .disabled(model.busy || !model.canPull)

                Button("Pull (Rebase)") {
                    Task { await model.pull(rebase: true) }
                }
                .disabled(model.busy || !model.canPull)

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

                if model.snapshot.upstream == nil && model.canPushToRemote {
                    Button("Publish Branch…") { requestPublish() }
                        .disabled(model.busy || remotes.isEmpty)
                }

                Button("Force Push", systemImage: "arrow.up.to.line") {
                    Task {
                        guard let root = model.root, let target = await model.prepareForcePush(), model.root == root else { return }
                        forceConfirmation = (root, target)
                        confirmingForcePush = true
                    }
                }
                .disabled(model.busy || !model.canPushToRemote)

                Divider()
                Button("Show Git Output") { model.showingOutput = true }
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
    private func remoteActionLabel(_ action: RemotePrimaryAction) -> some View {
        if case .pull(let behind, let ahead) = action, ahead > 0 {
            HStack(spacing: 5) {
                Label(behind.formatted(), systemImage: "arrow.down")
                Label(ahead.formatted(), systemImage: "arrow.up")
                Text("Pull")
            }
            .monospacedDigit()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Pull, \(behind.formatted()) behind and \(ahead.formatted()) ahead")
        } else {
            Label(action.title, systemImage: action.icon)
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
                        .disabled(model.busy || !model.snapshot.conflicts.isEmpty)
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

private struct TerminalGitViewPicker: View {
    @Binding var history: Bool
    let changeCount: Int

    var body: some View {
        let tabs = HStack(spacing: 2) {
            segment(
                changeCount == 0 ? "Changes" : "Changes (\(changeCount))",
                selected: !history
            ) { history = false }
            segment("History", selected: history) {
                history = true
            }
        }
        .padding(3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Git view")

        Group {
            if #available(macOS 26.0, *) {
                tabs.glassEffect(.regular, in: Capsule())
            } else {
                tabs.background(.regularMaterial, in: Capsule())
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func segment(
        _ title: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16), action)
        } label: {
            Text(title)
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .frame(maxWidth: .infinity, minHeight: 26)
                .padding(.horizontal, 8)
                .background(selected ? Color.primary.opacity(0.14) : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct TerminalGitGlassSurface<Content: View>: View {
    let cornerRadius: CGFloat
    let interactive: Bool
    let content: Content

    init(
        cornerRadius: CGFloat,
        interactive: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.interactive = interactive
        self.content = content()
    }

    @ViewBuilder
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        if #available(macOS 26.0, *) {
            if interactive {
                content.glassEffect(.regular.interactive(), in: shape)
            } else {
                content.glassEffect(.regular, in: shape)
            }
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay {
                    shape.strokeBorder(Color.primary.opacity(0.12))
                }
        }
    }
}
