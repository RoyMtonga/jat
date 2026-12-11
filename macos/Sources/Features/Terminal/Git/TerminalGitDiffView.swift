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
    @Binding var split: Bool
    let jumpPath: String?
    let commit: TerminalGit.Commit?
    let details: TerminalGit.CommitDetails?
    let fileVisibility: (Int, Bool) -> Void

    @State private var collapsed: Set<Int> = []
    @State private var requestedFile: Int?
    @State private var splitScroll = DiffHorizontalPosition()
    @State private var unifiedScroll = DiffHorizontalPosition()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                let allCollapsed = collapsed.count == patch.files.count
                let collapseAction = allCollapsed ? "Expand All Files" : "Collapse All Files"
                Button {
                    collapsed = allCollapsed ? [] : Set(patch.files.map(\.id))
                } label: {
                    Image(systemName: allCollapsed ? "chevron.up.chevron.down" : "chevron.down.chevron.up")
                }
                .accessibilityLabel(collapseAction)
                .help(collapseAction)
                .disabled(patch.files.isEmpty)

                Picker("Diff layout", selection: $split) {
                    Image(systemName: "rectangle.split.1x2")
                        .accessibilityLabel("Unified Diff")
                        .help("Unified Diff")
                        .tag(false)
                    Image(systemName: "rectangle.split.2x1")
                        .accessibilityLabel("Split Diff")
                        .help("Split Diff")
                        .tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(patch.files.isEmpty)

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
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if let commit {
                            commitHeader(commit)
                            Divider()
                        }
                        if patch.files.isEmpty {
                            Text("No text changes").foregroundStyle(.secondary).padding(8)
                        } else {
                            ForEach(patch.files) { file in
                                fileSection(file).id(file.id)
                                    .onAppear { fileVisibility(file.id, !collapsed.contains(file.id)) }
                                    .onChange(of: collapsed.contains(file.id)) { fileVisibility(file.id, !$0) }
                                    .onDisappear { fileVisibility(file.id, false) }
                            }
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

    private func commitHeader(_ commit: TerminalGit.Commit) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "person")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 40, height: 40)
                .background(Color.primary.opacity(0.065), in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(commit.author).font(.headline)
                        let date = (details?.date ?? commit.date).formatted(date: .abbreviated, time: .shortened)
                        Text(details.flatMap { $0.email.isEmpty ? nil : "\(date) · \($0.email)" } ?? date)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer(minLength: 8)
                    Button("Copy SHA", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(commit.id, forType: .string)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .fixedSize()
                    .help("Copy Commit SHA")
                }

                Text(details?.message ?? commit.subject)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(file.hunks.indices, id: \.self) { index in
                        hunkSection(file.hunks[index])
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

    private func hunkSection(_ hunk: TerminalGitPatch.Hunk) -> some View {
        VStack(alignment: .leading, spacing: 0) {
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
                    TerminalGitDiffText(rows: rows, lines: hunk.lines, side: .old, position: splitScroll)
                        .frame(maxWidth: .infinity)
                    Divider()
                    TerminalGitDiffText(rows: rows, lines: hunk.lines, side: .new, position: splitScroll)
                        .frame(maxWidth: .infinity)
                }
                .frame(height: CGFloat(rows.count) * TerminalGitDiffText.lineHeight)
            } else {
                TerminalGitDiffText(rows: rows, lines: hunk.lines, side: .unified, position: unifiedScroll)
                    .frame(height: CGFloat(hunk.lines.count) * TerminalGitDiffText.lineHeight)
            }
        }
    }
}

private struct TerminalGitDiffText: NSViewRepresentable {
    enum Side { case old, new, unified }
    let rows: [TerminalGitPatch.Row]
    let lines: [TerminalGitPatch.Line]
    let side: Side
    let position: DiffHorizontalPosition
    @Environment(\.colorScheme) private var colorScheme
    static let lineHeight: CGFloat = 19

    func makeNSView(context: Context) -> DiffRowBackground {
        let pane = DiffRowBackground()
        let scroll = pane.scroll
        let text = DiffCodeTextView(frame: .zero)
        scroll.documentView = text
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        text.drawsBackground = false
        text.isEditable = false
        text.isSelectable = true
        text.isHorizontallyResizable = true
        text.isVerticallyResizable = false
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainerInset = NSSize(width: 6, height: 0)
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.heightTracksTextView = false
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                  height: CGFloat.greatestFiniteMagnitude)
        text.autoresizingMask = []
        return pane
    }

    func updateNSView(_ pane: DiffRowBackground, context: Context) {
        let scroll = pane.scroll
        guard let text = scroll.documentView as? NSTextView else { return }
        let input = DiffRowBackground.RenderInput(lines: lines, side: side,
                                                  position: ObjectIdentifier(position), colorScheme: colorScheme)
        guard pane.renderInput != input else { return }
        let interval = JatPerformance.begin("Render diff hunk")
        defer { JatPerformance.end("Render diff hunk", interval) }
        pane.renderInput = input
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
        let columnCount = side == .unified ? 2 : 1
        let columnWidth = CGFloat(digits + 2) * font.maximumAdvancement.width
        let gutterWidth = ceil(CGFloat(columnCount) * columnWidth + 6)
        var gutterRows: [DiffRowBackground.Row] = []
        func append(_ line: TerminalGitPatch.Line?, other: TerminalGitPatch.Line?) {
            let numbers: [Int?]
            switch side {
            case .old: numbers = [line?.old]
            case .new: numbers = [line?.new]
            case .unified: numbers = [line?.old, line?.new]
            }
            gutterRows.append(.init(kind: line?.kind, numbers: numbers))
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
                        content.addAttribute(.backgroundColor, value: color.withAlphaComponent(0.37),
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

        pane.update(rows: gutterRows, width: gutterWidth, columnWidth: columnWidth, font: font)
        if text.attributedString() != content {
            text.textStorage?.setAttributedString(content)
        }
        if let layout = text.layoutManager, let container = text.textContainer {
            layout.ensureLayout(for: container)
            let size = layout.usedRect(for: container).size
            let rowCount = side == .unified ? lines.count : rows.count
            scroll.setDocumentSize(
                NSSize(width: ceil(size.width + 16), height: CGFloat(rowCount) * Self.lineHeight),
                position: position
            )
        }
    }
}

@MainActor
private final class DiffHorizontalPosition {
    private let views = NSHashTable<HorizontalDiffScrollView>.weakObjects()
    private(set) var offset: CGFloat = 0
    private(set) var contentWidth: CGFloat = 0

    func register(_ view: HorizontalDiffScrollView, naturalWidth: CGFloat) {
        views.add(view)
        if naturalWidth > contentWidth {
            contentWidth = naturalWidth
            for pane in views.allObjects { pane.applySharedPosition() }
        } else {
            view.applySharedPosition()
        }
    }

    func scroll(to offset: CGFloat, from source: HorizontalDiffScrollView) {
        guard self.offset != offset else { return }
        self.offset = offset
        for view in views.allObjects where view !== source {
            view.applySharedPosition()
        }
    }
}

private final class HorizontalDiffScrollView: NSScrollView {
    private weak var position: DiffHorizontalPosition?
    private var documentSize = NSSize.zero
    private var applyingPosition = false
    private var previousViewportWidth: CGFloat?

    func setDocumentSize(_ size: NSSize, position: DiffHorizontalPosition) {
        documentSize = size
        self.position = position
        position.register(self, naturalWidth: size.width)
    }

    func applySharedPosition() {
        guard let position, let documentView, !applyingPosition else { return }
        applyingPosition = true
        defer { applyingPosition = false }
        let size = NSSize(width: max(contentView.bounds.width, position.contentWidth), height: documentSize.height)
        if documentView.frame.size != size { documentView.setFrameSize(size) }
        let x = min(position.offset, max(0, size.width - contentView.bounds.width))
        if contentView.bounds.origin.x != x {
            contentView.scroll(to: NSPoint(x: x, y: 0))
            super.reflectScrolledClipView(contentView)
        }
    }

    override func layout() {
        super.layout()
        applySharedPosition()
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        guard clipView === contentView else { return }
        let width = clipView.bounds.width
        defer { previousViewportWidth = width }
        guard !applyingPosition, previousViewportWidth == width else { return }
        position?.scroll(to: clipView.bounds.origin.x, from: self)
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            if let enclosingScrollView {
                enclosingScrollView.scrollWheel(with: event)
            } else {
                nextResponder?.scrollWheel(with: event)
            }
        } else {
            super.scrollWheel(with: event)
        }
    }
}

private final class DiffCodeTextView: NSTextView {
    override var isOpaque: Bool { false }
}

private final class DiffRowBackground: NSView {
    struct RenderInput: Equatable {
        let lines: [TerminalGitPatch.Line]
        let side: TerminalGitDiffText.Side
        let position: ObjectIdentifier
        let colorScheme: ColorScheme
    }

    struct Row: Equatable {
        let kind: TerminalGitPatch.Line.Kind?
        let numbers: [Int?]
    }

    let scroll = HorizontalDiffScrollView()
    var renderInput: RenderInput?
    private var gutterWidth: NSLayoutConstraint?
    private var rows: [Row] = []
    private var columnWidth: CGFloat = 0
    private var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        let gutterWidth = scroll.leadingAnchor.constraint(equalTo: leadingAnchor)
        self.gutterWidth = gutterWidth
        NSLayoutConstraint.activate([
            gutterWidth,
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func update(rows: [Row], width: CGFloat, columnWidth: CGFloat, font: NSFont) {
        if gutterWidth?.constant != width { gutterWidth?.constant = width }
        guard self.rows != rows || self.columnWidth != columnWidth || self.font != font else { return }
        self.rows = rows
        self.columnWidth = columnWidth
        self.font = font
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let rowHeight = TerminalGitDiffText.lineHeight
        let start = max(0, Int(floor(dirtyRect.minY / rowHeight)))
        let end = min(rows.count, Int(ceil(dirtyRect.maxY / rowHeight)))
        guard start < end else { return }

        let gutter = gutterWidth?.constant ?? 0
        NSColor.labelColor.withAlphaComponent(0.04).setFill()
        NSRect(x: 0, y: dirtyRect.minY, width: gutter, height: dirtyRect.height).fill()
        NSColor.separatorColor.setFill()
        NSRect(x: gutter - 0.5, y: dirtyRect.minY, width: 0.5, height: dirtyRect.height).fill()

        for index in start..<end {
            let row = rows[index]
            let rect = NSRect(x: 0, y: CGFloat(index) * rowHeight, width: bounds.width, height: rowHeight)
            let color: NSColor
            switch row.kind {
            case .addition: color = .systemGreen
            case .deletion: color = .systemRed
            case nil:
                drawMissingLine(in: rect, gutter: gutter)
                continue
            default: color = .secondaryLabelColor
            }

            if row.kind == .addition || row.kind == .deletion {
                color.withAlphaComponent(0.15).setFill()
                rect.fill()
                color.withAlphaComponent(0.75).setFill()
                NSRect(x: 0, y: rect.minY, width: 2, height: rowHeight).fill()
                color.withAlphaComponent(0.3).setFill()
                if index == 0 || rows[index - 1].kind != row.kind {
                    NSRect(x: 0, y: rect.minY, width: rect.width, height: 0.5).fill()
                }
                if index == rows.count - 1 || rows[index + 1].kind != row.kind {
                    NSRect(x: 0, y: rect.maxY - 0.5, width: rect.width, height: 0.5).fill()
                }
            }

            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            for (column, number) in row.numbers.enumerated() {
                guard let number else { continue }
                let label = String(number) as NSString
                let size = label.size(withAttributes: attributes)
                let x = CGFloat(column + 1) * columnWidth - size.width
                label.draw(at: NSPoint(x: x, y: rect.midY - size.height / 2), withAttributes: attributes)
            }
        }
    }

    private func drawMissingLine(in rect: NSRect, gutter: CGFloat) {
        let fill = NSRect(x: gutter, y: rect.minY, width: max(0, rect.width - gutter), height: rect.height)
        NSColor.labelColor.withAlphaComponent(0.025).setFill()
        fill.fill()

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: fill).addClip()
        NSColor.labelColor.withAlphaComponent(0.08).setStroke()
        let stripes = NSBezierPath()
        stripes.lineWidth = 0.5
        let stagger = CGFloat(Int(rect.minY) % 7)
        for x in stride(from: fill.minX - rect.height - stagger, to: fill.maxX, by: 7) {
            stripes.move(to: NSPoint(x: x, y: rect.maxY))
            stripes.line(to: NSPoint(x: x + rect.height, y: rect.minY))
        }
        stripes.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
}
