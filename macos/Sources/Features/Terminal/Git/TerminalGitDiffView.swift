import SwiftUI

struct TerminalGitDiffCounts: View {
    let additions: Int?
    let deletions: Int?

    var body: some View {
        if let additions, let deletions {
            HStack(spacing: 4) {
                Text("+\(additions.formatted())")
                    .foregroundStyle(Color(nsColor: .systemGreen))
                Text("−\(deletions.formatted())")
                    .foregroundStyle(Color(nsColor: .systemRed))
            }
            .font(.caption.monospacedDigit())
            .fixedSize()
            .accessibilityLabel("\(additions) additions, \(deletions) deletions")
        } else {
            Text("Binary").font(.caption).foregroundStyle(.secondary).fixedSize()
        }
    }
}

struct TerminalGitDiffView: View {
    let patch: TerminalGitPatch
    let split: Bool
    let jumpPath: String?
    let commit: TerminalGit.Commit?
    let details: TerminalGit.CommitDetails?

    @State private var collapsed: Set<Int> = []
    @State private var requestedFile: Int?

    var body: some View {
        if patch.files.isEmpty {
            Text("No text changes").foregroundStyle(.secondary).padding()
        } else {
            VStack(spacing: 0) {
                HStack {
                    Button {
                        if collapsed.isEmpty {
                            collapsed = Set(patch.files.map(\.id))
                        } else {
                            collapsed.removeAll()
                        }
                    } label: {
                        Label(collapsed.isEmpty ? "Collapse All" : "Expand All", systemImage: "chevron.up.chevron.down")
                    }
                    Spacer()
                    if patch.files.count > 1 {
                        Menu {
                            ForEach(patch.files) { file in
                                Button(file.path) { requestedFile = file.id }
                            }
                        } label: {
                            Label("\(patch.files.count) changed files", systemImage: "list.bullet")
                        }
                        .fixedSize()
                    }
                    TerminalGitDiffCounts(additions: patch.files.map(\.additions).reduce(0, +),
                                          deletions: patch.files.map(\.deletions).reduce(0, +))
                }
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                Divider()

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if let commit { commitHeader(commit) }
                            ForEach(patch.files) { file in
                                fileSection(file).id(file.id)
                            }
                        }
                        .padding(10)
                    }
                    .task(id: jumpPath) {
                        if let jumpPath, let file = patch.files.first(where: { $0.path == jumpPath || $0.oldPath == jumpPath }) {
                            proxy.scrollTo(file.id, anchor: .top)
                        }
                    }
                    .onChange(of: requestedFile) { next in
                        if let next {
                            collapsed.remove(next)
                            proxy.scrollTo(next, anchor: .top)
                            requestedFile = nil
                        }
                    }
                }
            }
        }
    }

    private func commitHeader(_ commit: TerminalGit.Commit) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(commit.author, systemImage: "person.crop.circle").font(.headline)
                Spacer()
                Button("Copy SHA", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(commit.id, forType: .string)
                }
                .buttonStyle(.borderless)
            }
            let date = (details?.date ?? commit.date).formatted()
            Text(details.flatMap { $0.email.isEmpty ? nil : "\(date) · \($0.email)" } ?? date)
                .font(.callout).foregroundStyle(.secondary)
            Text(details?.message ?? commit.subject).textSelection(.enabled)
        }
        .padding(10)
    }

    private func fileSection(_ file: TerminalGitPatch.File) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if !collapsed.insert(file.id).inserted { collapsed.remove(file.id) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: collapsed.contains(file.id) ? "chevron.right" : "chevron.down")
                        .font(.caption.weight(.semibold))
                    Text(file.path).font(.system(.callout, design: .monospaced).weight(.medium))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if !file.hunks.isEmpty {
                        TerminalGitDiffCounts(additions: file.additions, deletions: file.deletions)
                    }
                }
                .padding(8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(Color.primary.opacity(0.055))
            .help(file.path)

            if !collapsed.contains(file.id) {
                ForEach(Array(file.notes.enumerated()), id: \.offset) { _, note in
                    Text(note).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled).padding(8)
                }
                ForEach(file.hunks.indices, id: \.self) { index in
                    let hunk = file.hunks[index]
                    Text(hunk.header)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04))
                        .help(hunk.header)
                    let rows = hunk.splitRows
                    if split {
                        HStack(spacing: 0) {
                            TerminalGitDiffText(rows: rows, lines: hunk.lines, side: .old)
                            Divider()
                            TerminalGitDiffText(rows: rows, lines: hunk.lines, side: .new)
                        }
                        .frame(height: CGFloat(rows.count) * TerminalGitDiffText.lineHeight)
                    } else {
                        TerminalGitDiffText(rows: rows, lines: hunk.lines, side: .unified)
                            .frame(height: CGFloat(hunk.lines.count) * TerminalGitDiffText.lineHeight)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay {
            RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.11))
                .allowsHitTesting(false)
        }
    }
}

private struct TerminalGitDiffText: NSViewRepresentable {
    enum Side { case old, new, unified }
    let rows: [TerminalGitPatch.Row]
    let lines: [TerminalGitPatch.Line]
    let side: Side
    static let lineHeight: CGFloat = 19

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = HorizontalDiffScrollView()
        let text = DiffCodeTextView(frame: .zero)
        let background = DiffRowBackground()
        background.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(background, positioned: .below, relativeTo: scroll.contentView)
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            background.topAnchor.constraint(equalTo: scroll.topAnchor),
            background.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
        ])
        scroll.rowBackground = background
        scroll.documentView = text
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        text.drawsBackground = false
        text.isEditable = false
        text.isSelectable = true
        text.isHorizontallyResizable = true
        text.isVerticallyResizable = false
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.heightTracksTextView = false
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                  height: CGFloat.greatestFiniteMagnitude)
        text.autoresizingMask = []
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = Self.lineHeight
        paragraph.maximumLineHeight = Self.lineHeight
        paragraph.defaultTabInterval = font.maximumAdvancement.width * 4
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ]
        let content = NSMutableAttributedString()
        let longest = lines.compactMap { [$0.old, $0.new].compactMap { $0 }.max() }.max() ?? 1
        let digits = max(3, String(longest).count)
        func number(_ value: Int?) -> String {
            let number = value.map(String.init) ?? ""
            return String(repeating: " ", count: max(0, digits - number.count)) + number
        }
        func append(_ line: TerminalGitPatch.Line?, other: TerminalGitPatch.Line?) {
            let gutter: String
            switch side {
            case .old: gutter = " \(number(line?.old))  "
            case .new: gutter = " \(number(line?.new))  "
            case .unified:
                let mark = line?.kind == .addition ? "+" : (line?.kind == .deletion ? "−" : " ")
                gutter = " \(number(line?.old)) \(number(line?.new)) \(mark) "
            }
            let start = content.length
            content.append(NSAttributedString(string: gutter, attributes: attributes))
            let gutterColor: NSColor
            switch line?.kind {
            case .addition: gutterColor = .systemGreen
            case .deletion: gutterColor = .systemRed
            default: gutterColor = .secondaryLabelColor
            }
            content.addAttribute(.foregroundColor, value: gutterColor, range: NSRange(location: start, length: gutter.utf16.count))
            let sourceStart = content.length
            let source = (line?.text ?? "").replacingOccurrences(of: "\r", with: "␍")
            content.append(NSAttributedString(string: source + "\n", attributes: attributes))
            let sourceLength = source.utf16.count
            if let line {
                let tokens = side == .old || line.kind == .deletion ? line.oldTokens : line.tokens
                for token in tokens where token.range.upperBound <= sourceLength {
                    let color: NSColor
                    switch token.kind {
                    case .keyword: color = .systemPurple
                    case .string: color = .systemOrange
                    case .comment: color = .secondaryLabelColor
                    case .number: color = .systemPink
                    case .type: color = .systemTeal
                    case .function: color = .systemBlue
                    }
                    content.addAttribute(.foregroundColor, value: color,
                                         range: NSRange(location: sourceStart + token.range.lowerBound, length: token.range.count))
                }
                if line.kind == .addition || line.kind == .deletion {
                    let color: NSColor = line.kind == .addition ? .systemGreen : .systemRed
                    if let other, let span = TerminalGitPatch.changedSpan(line.text, comparedTo: other.text) {
                        content.addAttribute(.backgroundColor, value: color.withAlphaComponent(0.33),
                                             range: NSRange(location: sourceStart + span.lowerBound, length: span.count))
                    }
                }
            }
        }

        if side == .unified {
            var counterparts: [Int: TerminalGitPatch.Line] = [:]
            var reverse: [Int: TerminalGitPatch.Line] = [:]
            for row in rows {
                if let left = row.left, let right = row.right, left.kind == .deletion, right.kind == .addition,
                   let old = left.old, let new = right.new {
                    counterparts[old] = right
                    reverse[new] = left
                }
            }
            for line in lines {
                let other = line.kind == .deletion ? line.old.flatMap { counterparts[$0] } : line.new.flatMap { reverse[$0] }
                append(line, other: other)
            }
        } else {
            for row in rows {
                append(side == .old ? row.left : row.right, other: side == .old ? row.right : row.left)
            }
        }

        let kinds: [TerminalGitPatch.Line.Kind?]
        switch side {
        case .unified: kinds = lines.map { $0.kind }
        case .old: kinds = rows.map { $0.left?.kind }
        case .new: kinds = rows.map { $0.right?.kind }
        }
        if let background = (scroll as? HorizontalDiffScrollView)?.rowBackground, background.kinds != kinds {
            background.kinds = kinds
            background.needsDisplay = true
        }
        if text.attributedString() != content {
            text.textStorage?.setAttributedString(content)
        }
        if let layout = text.layoutManager, let container = text.textContainer {
            layout.ensureLayout(for: container)
            let size = layout.usedRect(for: container).size
            let rowCount = side == .unified ? lines.count : rows.count
            text.setFrameSize(NSSize(width: ceil(size.width + 10), height: CGFloat(rowCount) * Self.lineHeight))
        }
    }
}

private final class HorizontalDiffScrollView: NSScrollView {
    weak var rowBackground: DiffRowBackground?

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

private final class DiffCodeTextView: NSTextView {
    override var isOpaque: Bool { false }
}

private final class DiffRowBackground: NSView {
    var kinds: [TerminalGitPatch.Line.Kind?] = []
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let rowHeight = TerminalGitDiffText.lineHeight
        let start = max(0, Int(floor(dirtyRect.minY / rowHeight)))
        let end = min(kinds.count, Int(ceil(dirtyRect.maxY / rowHeight)))
        guard start < end else { return }
        for index in start..<end {
            let color: NSColor
            switch kinds[index] {
            case .addition: color = .systemGreen.withAlphaComponent(0.12)
            case .deletion: color = .systemRed.withAlphaComponent(0.12)
            case nil: color = .quaternaryLabelColor.withAlphaComponent(0.08)
            default: continue
            }
            color.setFill()
            NSRect(x: 0, y: CGFloat(index) * rowHeight, width: bounds.width, height: rowHeight).fill()
        }
    }
}
