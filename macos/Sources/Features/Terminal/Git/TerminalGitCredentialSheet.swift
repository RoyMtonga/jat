import SwiftUI

struct TerminalGitCredentialSheet: View {
    let authentication: TerminalGitWorkspace.Authentication
    let cancel: () -> Void

    @State private var answer = ""
    @State private var submitted = false
    @FocusState private var focused: Bool

    private var validAnswer: Bool {
        !answer.isEmpty && answer.utf8.count < 4096 && !answer.contains(where: \.isNewline) && !answer.contains("\0")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Git Sign-In", systemImage: "lock")
                .font(.headline)
            Text(authentication.command)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if submitted {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for Git…").foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    if authentication.request.prompt.field == .password {
                        Text("Password or token for \(authentication.request.prompt.host)")
                        SecureField("Password or token", text: $answer)
                            .focused($focused)
                            .onSubmit(submit)
                    } else {
                        Text("Username for \(authentication.request.prompt.host)")
                        TextField("Username", text: $answer)
                            .focused($focused)
                            .onSubmit(submit)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Continue", action: submit).keyboardShortcut(.defaultAction)
                    .disabled(submitted || !validAnswer)
            }
        }
        .padding(18)
        .frame(width: 360)
        .onAppear { focused = true }
    }

    private func submit() {
        guard !submitted, validAnswer else { return }
        submitted = true
        authentication.request.reply(answer)
        answer = ""
    }
}
