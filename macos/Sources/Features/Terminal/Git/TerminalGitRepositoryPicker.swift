import SwiftUI

struct TerminalGitRepositoryPicker: View {
    let open: [String]
    let recent: [String]
    let selectedPath: String?
    let followsTerminal: Bool
    let select: (String) -> Void
    let follow: () -> Void
    let choose: () -> Void

    @State private var query = ""
    @State private var keyboardSelection: String?
    @FocusState private var searchFocused: Bool

    private var openMatches: [String] { open.filter(matches) }
    private var recentMatches: [String] {
        let openPaths = Set(open)
        return recent.filter { !openPaths.contains($0) && matches($0) }
    }
    private var results: [String] { openMatches + recentMatches }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search repositories…", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit {
                        if let choice = keyboardSelection ?? results.first { select(choice) }
                    }
                    .onMoveCommand(perform: moveSelection)
            }
            .padding(10)
            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        if results.isEmpty {
                            Text(query.isEmpty ? "No repositories yet" : "No matching repositories")
                                .foregroundStyle(.secondary)
                                .padding(7)
                        }
                        repositorySection("Open in Jat", paths: openMatches)
                        repositorySection("Recent Repositories", paths: recentMatches)
                    }
                    .padding(6)
                }
                .frame(height: min(280, max(52, CGFloat(results.count) * 40 + 50)))
                .onChange(of: keyboardSelection) { path in
                    if let path { proxy.scrollTo(path) }
                }
            }

            Divider()
            VStack(alignment: .leading, spacing: 2) {
                Button(action: follow) {
                    HStack {
                        Label("Follow Terminal", systemImage: "terminal")
                        Spacer()
                        if followsTerminal { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                    }
                    .padding(7)
                    .contentShape(Rectangle())
                }
                Button(action: choose) {
                    Label("Choose Repository…", systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(7)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .padding(6)
        }
        .frame(width: 320)
        .onAppear { searchFocused = true }
        .onChange(of: query) { _ in keyboardSelection = results.first }
    }

    @ViewBuilder
    private func repositorySection(_ title: String, paths: [String]) -> some View {
        if !paths.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                ForEach(paths, id: \.self) { path in
                    let name = URL(fileURLWithPath: path).lastPathComponent
                    Button { select(path) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(name).lineLimit(1).truncationMode(.middle)
                                Text((path as NSString).abbreviatingWithTildeInPath)
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 5)
                            if path == selectedPath {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(keyboardSelection == path ? Color.accentColor.opacity(0.20) : .clear,
                                    in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(path == selectedPath ? .isSelected : [])
                    .id(path)
                }
            }
        }
    }

    private func matches(_ path: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || path.localizedStandardContains(term)
    }

    private func moveSelection(_ direction: MoveCommandDirection) {
        let paths = results
        guard !paths.isEmpty, direction == .up || direction == .down else { return }
        if let keyboardSelection, let index = paths.firstIndex(of: keyboardSelection) {
            let offset = direction == .up ? -1 : 1
            self.keyboardSelection = paths[min(max(0, index + offset), paths.count - 1)]
        } else {
            keyboardSelection = direction == .up ? paths.last : paths.first
        }
    }
}
