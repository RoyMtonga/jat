import SwiftUI

struct TerminalGitFeedback: View {
    @ObservedObject var model: TerminalGitWorkspace
    @Binding var history: Bool
    let visible: Bool
    let openTerminal: (String?) -> Void
    let requestPublish: () -> Void

    @State private var dismissedReadIssues: Set<ReadIssue> = []

    private enum ReadIssue: Hashable {
        case status(String)
        case history(String)
        case graph(String)

        var message: String {
            switch self {
            case .status: "Couldn’t refresh Git status."
            case .history: "Couldn’t load branch history."
            case .graph: "Couldn’t refresh the commit graph."
            }
        }

        var details: String {
            switch self {
            case .status(let details), .history(let details), .graph(let details):
                TerminalGit.CommandResult.redact(details)
            }
        }
    }

    private var readIssues: [ReadIssue] {
        [model.historyError.map(ReadIssue.graph),
         model.branchHistoryError.map(ReadIssue.history),
         model.refreshError.map(ReadIssue.status)].compactMap { $0 }
    }

    private var visibleReadIssue: ReadIssue? {
        readIssues.first { issue in
            guard !dismissedReadIssues.contains(issue) else { return false }
            switch issue {
            case .graph: return model.inspector == .graph
            case .history: return history
            case .status: return true
            }
        }
    }

    var body: some View {
        Group {
            if visible {
                if let status = model.activeOperation {
                    toast(status, progress: true) { outputButton }
                } else if let notice = model.notice, notice.failed {
                    toast(notice.message, failed: true) {
                        recoveryButton(notice.recovery)
                        if model.root != nil { outputButton }
                        dismissButton { model.dismissNotice() }
                    }
                } else if let error = model.error {
                    toast(error, failed: true) {
                        Button("Open in Terminal") {
                            model.error = nil
                            openTerminal(model.root)
                        }
                        dismissButton { model.error = nil }
                    }
                } else if let error = model.composerError {
                    toast(error, failed: true) {
                        dismissButton { model.composerError = nil }
                    }
                } else if let issue = visibleReadIssue {
                    toast(issue.message, failed: true, details: issue.details) {
                        Button("Retry") { retry(issue) }
                        dismissButton { dismissedReadIssues.insert(issue) }
                    }
                } else if let notice = model.notice {
                    toast(notice.message) { dismissButton { model.dismissNotice() } }
                }
            }
        }
        .onChange(of: readIssues) { current in
            dismissedReadIssues.formIntersection(current)
        }
        .onChange(of: model.root) { _ in dismissedReadIssues.removeAll() }
    }

    private func toast<Actions: View>(_ message: String, failed: Bool = false, progress: Bool = false,
                                     details: String? = nil, @ViewBuilder actions: () -> Actions) -> some View {
        let message = TerminalGit.CommandResult.redact(message)
        let tint: Color = failed ? Color(nsColor: .systemOrange) : .secondary
        let label = HStack(alignment: .firstTextBaseline, spacing: 8) {
            if progress {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            } else {
                Image(systemName: failed ? "exclamationmark.circle" : "checkmark.circle")
                    .foregroundStyle(tint)
                    .accessibilityLabel(failed ? "Git error" : "Git operation completed")
            }
            Text(message)
                .font(.callout)
        }
        .help(details ?? message)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                label.lineLimit(1)
                HStack(spacing: 8, content: actions)
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: 6) {
                label.lineLimit(3)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8, content: actions).fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 4, content: actions)
                }
            }
        }
        .controlSize(.small)
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.primary.opacity(0.12))
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Git notification")
        .frame(maxWidth: 620, alignment: .leading)
    }

    private var outputButton: some View {
        Button("Git Output") { model.showingOutput = true }
    }

    private func dismissButton(_ dismiss: @escaping () -> Void) -> some View {
        Button(action: dismiss) {
            Image(systemName: "xmark")
                .frame(minWidth: 22, minHeight: 22)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Dismiss Git Message")
        .help("Dismiss")
    }

    @ViewBuilder
    private func recoveryButton(_ recovery: TerminalGitNotice.Recovery?) -> some View {
        switch recovery {
        case .terminal:
            Button("Open in Terminal") {
                model.dismissNotice()
                openTerminal(model.root)
            }
        case .changes:
            Button("Review Changes") {
                model.dismissNotice()
                history = false
                model.inspect(nil)
            }
        case .rebase:
            Button("Pull (Rebase)") { Task { await model.pull(rebase: true) } }
                .disabled(!model.canRebase)
        case .publish:
            Button("Publish Branch…", action: requestPublish)
                .disabled(model.context?.remotes.isEmpty != false || !model.canPushToRemote)
        case .fetch:
            Button("Fetch") { Task { await model.fetch() } }
        case .retryFetch:
            Button("Retry") { Task { await model.retryFetch() } }
        case nil:
            EmptyView()
        }
    }

    private func retry(_ issue: ReadIssue) {
        Task {
            switch issue {
            case .status:
                await model.refresh(history: history)
            case .history:
                await model.loadBranchHistory()
            case .graph:
                await model.refresh(history: history)
                if model.historyError != nil { await model.loadHistory() }
            }
        }
    }
}
