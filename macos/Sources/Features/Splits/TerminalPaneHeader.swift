import SwiftUI

enum TerminalPaneStyle: String {
    case rounded
    case compact

    static let preferenceKey = "TerminalPaneStyle"

    static var current: Self {
        UserDefaults.ghostty.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .rounded
    }
}

enum TerminalPaneCommand {
    case splitRight
    case splitBelow
    case toggleZoom
    case close
    case float
    case dock
    case minimize
    case restore

    func title(isZoomed: Bool) -> String {
        switch self {
        case .splitRight: "Split Right"
        case .splitBelow: "Split Below"
        case .toggleZoom: isZoomed ? "Restore Split Layout" : "Zoom Pane"
        case .close: "Close Pane"
        case .float: "Float Pane"
        case .dock: "Dock Pane"
        case .minimize: "Minimize Pane"
        case .restore: "Restore Floating Pane"
        }
    }

    func symbol(isZoomed: Bool) -> String {
        switch self {
        case .splitRight: "rectangle.split.2x1"
        case .splitBelow: "rectangle.split.1x2"
        case .toggleZoom: isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        case .close: "xmark"
        case .float: "square.on.square"
        case .dock: "rectangle.inset.filled"
        case .minimize: "minus"
        case .restore: "arrow.up.left.and.arrow.down.right"
        }
    }
}

struct TerminalPaneHeader: View {
    private enum FocusTarget: Hashable {
        case command(TerminalPaneCommand)
        case overflow
    }

    @EnvironmentObject private var ghostty: Ghostty.App
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var surfaceView: Ghostty.SurfaceView

    let width: CGFloat
    let isActive: Bool
    let isZoomed: Bool
    let commands: [TerminalPaneCommand]
    var move: ((DragGesture.Value, Bool) -> Void)?
    var focus: (() -> Void)?
    let action: (TerminalPaneCommand) -> Void

    @State private var hovering = false
    @State private var hoveringDragHandle = false
    @State private var dragging = false
    @FocusState private var keyboardFocus: FocusTarget?
    @AccessibilityFocusState private var accessibilityFocus: FocusTarget?

    private var showsControls: Bool {
        !dragging && (hovering || hoveringDragHandle || keyboardFocus != nil || accessibilityFocus != nil)
    }

    private var title: String {
        surfaceView.title.isEmpty ? "Terminal" : surfaceView.title
    }

    private var directory: String? {
        guard let pwd = surfaceView.pwd, !pwd.isEmpty else { return nil }
        let path = (pwd as NSString).abbreviatingWithTildeInPath
        return title == pwd || title == path || title.hasSuffix(" " + path) ? nil : path
    }

    var body: some View {
        HStack(spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: "terminal")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(title)
                    .foregroundStyle(isActive ? .primary : .secondary)
                if let directory {
                    Text(directory)
                        .foregroundStyle(.secondary)
                        .truncationMode(.middle)
                        .layoutPriority(-1)
                }
            }
            .font(.system(size: 11))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 28)
            .overlay {
                if move == nil, ghostty.config.dragHandle != .never {
                    Ghostty.SurfaceDragSource(
                        surfaceView: surfaceView, isDragging: $dragging, isHovering: $hoveringDragHandle
                    )
                    .help("Drag to move pane")
                    .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named(TerminalPaneCoordinates.workspace))
                    .onChanged { move?($0, false) }
                    .onEnded { move?($0, true) },
                including: move == nil ? .none : .all
            )
            .simultaneousGesture(TapGesture().onEnded { focus?() }, including: focus == nil ? .none : .all)
            .accessibilityElement(children: .combine)

            Group {
                if width < CGFloat(commands.count * 24 + 94) {
                    overflowMenu
                } else {
                    HStack(spacing: 0) {
                        ForEach(commands, id: \.self, content: commandButton)
                    }
                }
            }
            .foregroundStyle(.secondary)
            .opacity(showsControls ? 1 : 0)
            .allowsHitTesting(showsControls)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.125), value: showsControls)
        }
        .padding(.horizontal, 7)
        .frame(height: 28)
        .background(.primary.opacity(0.045))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private func commandButton(_ command: TerminalPaneCommand) -> some View {
        let label = command.title(isZoomed: isZoomed)
        return Button { action(command) } label: {
            Image(systemName: command.symbol(isZoomed: isZoomed))
                .font(.system(size: 11))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
        .focusable()
        .focused($keyboardFocus, equals: .command(command))
        .accessibilityFocused($accessibilityFocus, equals: .command(command))
    }

    private var overflowMenu: some View {
        Menu {
            ForEach(commands, id: \.self) { command in
                Button { action(command) } label: {
                    Label(command.title(isZoomed: isZoomed), systemImage: command.symbol(isZoomed: isZoomed))
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11))
                .frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Pane Actions")
        .help("Pane Actions")
        .focusable()
        .focused($keyboardFocus, equals: .overflow)
        .accessibilityFocused($accessibilityFocus, equals: .overflow)
    }
}
