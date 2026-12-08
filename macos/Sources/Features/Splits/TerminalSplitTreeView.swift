import SwiftUI

/// A single operation within the split tree.
///
/// Rather than binding the split tree (which is immutable), any mutable operations are
/// exposed via this enum to the embedder to handle.
enum TerminalSplitOperation {
    case resize(Resize)
    case drop(Drop)
    case pane(Pane)
    case moveFloating(Ghostty.SurfaceView, CGRect)
    case dockFloating(Drop)
    case focusFloating(Ghostty.SurfaceView)
    case workspaceGeometry(WorkspaceGeometry)

    struct WorkspaceGeometry: Equatable {
        let size: CGSize
        let dockedBounds: [UUID: CGRect]
    }

    struct Pane {
        let surfaceView: Ghostty.SurfaceView
        let command: TerminalPaneCommand
        let onLayoutChange: (() -> Void)?
        var frame: CGRect?
    }

    struct Resize {
        let node: SplitTree<Ghostty.SurfaceView>.Node
        let ratio: Double
    }

    struct Drop {
        /// The surface being dragged.
        let payload: Ghostty.SurfaceView

        /// The surface it was dragged onto
        let destination: Ghostty.SurfaceView

        /// The zone it was dropped to determine how to split the destination.
        let zone: TerminalSplitDropZone
    }
}

private struct TerminalPanePresentation {
    let style: TerminalPaneStyle
    let isZoomed: Bool
    let opacity: Double

    var isRounded: Bool { style == .rounded }
}

struct TerminalSplitTreeView: View {
    private typealias Layout = TerminalDockedPaneLayout<Ghostty.SurfaceView>

    private struct PanelDrag {
        let id: UUID
        let frame: CGRect
        var destination: DockDestination?
    }

    private struct DockDestination {
        let surface: Ghostty.SurfaceView
        let zone: TerminalSplitDropZone
        let frame: CGRect
    }

    let tree: SplitTree<Ghostty.SurfaceView>
    let floatingPanes: [UUID: TerminalFloatingPane]
    let showsPaneChrome: Bool
    let action: (TerminalSplitOperation) -> Void

    @AppStorage(TerminalPaneStyle.preferenceKey, store: UserDefaults.ghostty)
    private var style: TerminalPaneStyle = .rounded
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var chromeOpacity = 1.0
    @State private var chromeRevision = 0
    @State private var drag: PanelDrag?

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { area in
                dockedLayout(in: area.size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlayPreferenceValue(TerminalDockedPaneBounds.self) { anchors in
                        GeometryReader { overlay in
                            let bounds = anchors.mapValues { overlay[$0] }
                            let geometry = TerminalSplitOperation.WorkspaceGeometry(size: overlay.size, dockedBounds: bounds)
                            ZStack(alignment: .topLeading) {
                                if let destination = drag?.destination {
                                    GeometryReader { preview in
                                        destination.zone.overlay(in: preview)
                                    }
                                    .frame(width: destination.frame.width, height: destination.frame.height)
                                    .offset(x: destination.frame.minX, y: destination.frame.minY)
                                    .allowsHitTesting(false)
                                }
                                ForEach(visiblePanels, id: \.id) { surface in
                                    floatingPanel(surface, in: overlay.size, dockedBounds: bounds)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .allowsHitTesting(!visiblePanels.isEmpty)
                            .onAppear { action(.workspaceGeometry(geometry)) }
                            .onChange(of: geometry) { action(.workspaceGeometry($0)) }
                        }
                    }
            }
            .coordinateSpace(name: TerminalPaneCoordinates.workspace)

            if !minimizedPanels.isEmpty {
                TerminalMinimizedPaneBar(surfaces: minimizedPanels) { surface in
                    perform(.pane(.init(surfaceView: surface, command: .restore, onLayoutChange: nil)))
                }
            }
        }
        .task(id: chromeRevision) {
            guard chromeOpacity < 1 else { return }
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            guard !Task.isCancelled else { return }
            chromeOpacity = 1
        }
        .onChange(of: reduceMotion) { reduced in
            if reduced { chromeOpacity = 1 }
        }
    }

    private var visiblePanels: [Ghostty.SurfaceView] {
        tree.filter { floatingPanes[$0.id]?.minimized == false }
    }

    private var minimizedPanels: [Ghostty.SurfaceView] {
        tree.filter { floatingPanes[$0.id]?.minimized == true }
    }

    @ViewBuilder
    private func dockedLayout(in size: CGSize) -> some View {
        if let node = tree.zoomed ?? tree.root,
           let layout = Layout(node, excluding: Set(floatingPanes.keys)) {
            let dockedCount = tree.filter { floatingPanes[$0.id] == nil }.count
            let presentation = showsPaneChrome && tree.isSplit
                ? TerminalPanePresentation(style: style, isZoomed: tree.zoomed != nil, opacity: chromeOpacity)
                : nil
            TerminalSplitSubtreeView(
                layout: layout,
                isRoot: !tree.isSplit,
                canFloat: dockedCount > 1,
                presentation: presentation
            ) { operation in
                if case .pane(var pane) = operation, pane.command == .float {
                    pane.frame = TerminalFloatingPane.initialFrame(from: pane.frame, in: size)
                    perform(.pane(pane))
                } else {
                    perform(operation)
                }
            }
            // Retain the split tree's established structural identity for surface hosting.
            .id(node.structuralIdentity)
            .padding(presentation?.isRounded == true ? 4 : 0)
        }
    }

    @ViewBuilder
    private func floatingPanel(
        _ surface: Ghostty.SurfaceView, in size: CGSize, dockedBounds: [UUID: CGRect]
    ) -> some View {
        if let entry = floatingPanes[surface.id] {
            let stored = entry.frame ?? TerminalFloatingPane.initialFrame(from: nil, in: size)
            let original = TerminalFloatingPane.clamped(stored, in: size)
            let frame = drag?.id == surface.id ? (drag?.frame ?? original) : original
            TerminalFloatingPanel(surface: surface, width: frame.width, opacity: chromeOpacity) { command in
                perform(.pane(.init(surfaceView: surface, command: command, onLayoutChange: nil)))
            } focus: {
                action(.focusFloating(surface))
            } move: { gesture, finished in
                let moved = TerminalFloatingPane.clamped(
                    original.offsetBy(dx: gesture.translation.width, dy: gesture.translation.height), in: size
                )
                let destination = dockDestination(at: gesture.location, bounds: dockedBounds)
                if finished {
                    drag = nil
                    if let destination {
                        action(.dockFloating(.init(payload: surface, destination: destination.surface, zone: destination.zone)))
                        fadeAfterPointerAction()
                    } else {
                        action(.moveFloating(surface, moved))
                        action(.focusFloating(surface))
                    }
                } else {
                    drag = .init(id: surface.id, frame: moved, destination: destination)
                }
            } resize: { gesture, finished in
                let limits = CGSize(width: max(0, size.width - original.minX), height: max(0, size.height - original.minY))
                let resized = TerminalFloatingPane.clamped(CGRect(
                    x: 0, y: 0, width: original.width + gesture.translation.width,
                    height: original.height + gesture.translation.height
                ), in: limits).offsetBy(dx: original.minX, dy: original.minY)
                if finished {
                    drag = nil
                    action(.moveFloating(surface, resized))
                } else {
                    drag = .init(id: surface.id, frame: resized)
                }
            }
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
            .zIndex(drag?.id == surface.id ? Double(Int.max) : Double(entry.order))
        }
    }

    private func dockDestination(at point: CGPoint, bounds: [UUID: CGRect]) -> DockDestination? {
        for surface in tree where floatingPanes[surface.id] == nil {
            guard let frame = bounds[surface.id], frame.contains(point) else { continue }
            let distance = min(point.x - frame.minX, frame.maxX - point.x,
                               point.y - frame.minY, frame.maxY - point.y)
            guard distance <= 24 else { return nil }
            let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
            return .init(surface: surface, zone: .calculate(at: local, in: frame.size), frame: frame)
        }
        return nil
    }

    private func fadeAfterPointerAction() {
        guard !reduceMotion else { return }
        chromeOpacity = 0.82
        chromeRevision += 1
    }

    private func perform(_ operation: TerminalSplitOperation) {
        guard case .pane(var pane) = operation else {
            action(operation)
            return
        }
        switch NSApp.currentEvent?.type {
        case .leftMouseDown, .leftMouseUp:
            pane = .init(surfaceView: pane.surfaceView, command: pane.command,
                         onLayoutChange: fadeAfterPointerAction, frame: pane.frame)
        default:
            break
        }
        action(.pane(pane))
    }
}

private struct TerminalSplitSubtreeView: View {
    @EnvironmentObject var ghostty: Ghostty.App

    let layout: TerminalDockedPaneLayout<Ghostty.SurfaceView>
    var isRoot: Bool = false
    let canFloat: Bool
    let presentation: TerminalPanePresentation?
    let action: (TerminalSplitOperation) -> Void

    var body: some View {
        switch layout {
        case .leaf(let leafView):
            TerminalSplitLeaf(
                surfaceView: leafView, isSplit: !isRoot, canFloat: canFloat, presentation: presentation, action: action
            )

        case .split(let split, let left, let right):
            let splitViewDirection: SplitViewDirection = switch split.direction {
            case .horizontal: .horizontal
            case .vertical: .vertical
            }

            SplitView(
                splitViewDirection,
                .init(get: {
                    CGFloat(split.ratio)
                }, set: {
                    action(.resize(.init(node: .split(split), ratio: $0)))
                }),
                dividerColor: presentation?.isRounded == true ? .clear : ghostty.config.splitDividerColor,
                resizeIncrements: .init(width: 1, height: 1),
                left: {
                    TerminalSplitSubtreeView(layout: left, canFloat: canFloat, presentation: presentation, action: action)
                },
                right: {
                    TerminalSplitSubtreeView(layout: right, canFloat: canFloat, presentation: presentation, action: action)
                },
                onEqualize: {
                    guard let surface = left.firstSurface.surface else { return }
                    ghostty.splitEqualize(surface: surface)
                }
            )
        }
    }
}

private struct TerminalSplitLeaf: View {
    @Environment(\.ghosttyLastFocusedSurface) private var lastFocusedSurface
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let surfaceView: Ghostty.SurfaceView
    let isSplit: Bool
    let canFloat: Bool
    let presentation: TerminalPanePresentation?
    let action: (TerminalSplitOperation) -> Void

    @State private var dropState: DropState = .idle
    @State private var isSelfDragging: Bool = false

    private var isActive: Bool {
        lastFocusedSurface?.value === surfaceView
    }

    private func pane(size: CGSize, frame: CGRect) -> some View {
        let showsHeader = presentation != nil && size.height >= 44
        return VStack(spacing: 0) {
            if showsHeader, let presentation {
                TerminalPaneHeader(
                    surfaceView: surfaceView, width: size.width, isActive: isActive, isZoomed: presentation.isZoomed,
                    commands: canFloat ? [.splitRight, .splitBelow, .toggleZoom, .float, .close] : [.splitRight, .splitBelow, .close]
                ) { command in
                    action(.pane(.init(surfaceView: surfaceView, command: command, onLayoutChange: nil, frame: frame)))
                }
                .modifier(TerminalPaneChromeFade(opacity: presentation.opacity, reduceMotion: reduceMotion))
            }
            Ghostty.InspectableSurface(
                surfaceView: surfaceView, isSplit: isSplit, showsGrabHandle: !showsHeader
            )
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let cornerRadius: CGFloat = presentation?.isRounded == true ? 10 : 0
            let shape = RoundedRectangle(cornerRadius: cornerRadius)
            let inset: CGFloat = presentation?.isRounded == true ? 4 : 0
            let contentSize = CGSize(
                width: max(0, geometry.size.width - inset * 2),
                height: max(0, geometry.size.height - inset * 2)
            )
            pane(size: contentSize, frame: geometry.frame(in: .named(TerminalPaneCoordinates.workspace)))
                .clipShape(shape)
                .overlay {
                    if let presentation, presentation.isRounded {
                        shape.strokeBorder(
                            Color.primary.opacity(0.12),
                            lineWidth: 1
                        )
                        .modifier(TerminalPaneChromeFade(opacity: presentation.opacity, reduceMotion: reduceMotion))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .padding(inset)
                .background {
                    // If we're dragging ourself, we hide the entire drop zone. This makes
                    // it so that a released drop animates back to its source properly
                    // so it is a proper invalid drop zone.
                    if !isSelfDragging {
                        Color.clear
                            .onDrop(of: [.ghosttySurfaceId], delegate: SplitDropDelegate(
                                dropState: $dropState,
                                viewSize: geometry.size,
                                destinationSurface: surfaceView,
                                action: action
                            ))
                    }
                }
                .overlay {
                    if !isSelfDragging, case .dropping(let zone) = dropState {
                        zone.overlay(in: geometry)
                            .allowsHitTesting(false)
                    }
                }
                .onPreferenceChange(Ghostty.DraggingSurfaceKey.self) { value in
                    isSelfDragging = value == surfaceView.id
                    if isSelfDragging {
                        dropState = .idle
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Terminal pane")
        }
        .anchorPreference(key: TerminalDockedPaneBounds.self, value: .bounds) { [surfaceView.id: $0] }
    }

    private enum DropState: Equatable {
        case idle
        case dropping(TerminalSplitDropZone)
    }

    private struct SplitDropDelegate: DropDelegate {
        @Binding var dropState: DropState
        let viewSize: CGSize
        let destinationSurface: Ghostty.SurfaceView
        let action: (TerminalSplitOperation) -> Void

        func validateDrop(info: DropInfo) -> Bool {
            info.hasItemsConforming(to: [.ghosttySurfaceId])
        }

        func dropEntered(info: DropInfo) {
            dropState = .dropping(.calculate(at: info.location, in: viewSize))
        }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            // For some reason dropUpdated is sent after performDrop is called
            // and we don't want to reset our drop zone to show it so we have
            // to guard on the state here.
            guard case .dropping = dropState else { return DropProposal(operation: .forbidden) }
            dropState = .dropping(.calculate(at: info.location, in: viewSize))
            return DropProposal(operation: .move)
        }

        func dropExited(info: DropInfo) {
            dropState = .idle
        }

        func performDrop(info: DropInfo) -> Bool {
            let zone = TerminalSplitDropZone.calculate(at: info.location, in: viewSize)
            dropState = .idle

            // Load the dropped surface asynchronously using Transferable
            let providers = info.itemProviders(for: [.ghosttySurfaceId])
            guard let provider = providers.first else { return false }

            // Capture action before the async closure
            _ = provider.loadTransferable(type: Ghostty.SurfaceView.self) { [weak destinationSurface] result in
                switch result {
                case .success(let sourceSurface):
                    DispatchQueue.main.async {
                        // Don't allow dropping on self
                        guard let destinationSurface else { return }
                        guard sourceSurface !== destinationSurface else { return }
                        action(.drop(.init(payload: sourceSurface, destination: destinationSurface, zone: zone)))
                    }

                case .failure:
                    break
                }
            }

            return true
        }
    }
}

struct TerminalPaneChromeFade: ViewModifier {
    let opacity: Double
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .opacity(reduceMotion ? 1 : opacity)
            .animation(!reduceMotion && opacity == 1 ? .easeOut(duration: 0.16) : nil, value: opacity)
    }
}

enum TerminalSplitDropZone: String, Equatable {
    case top
    case bottom
    case left
    case right

    var direction: SplitTree<Ghostty.SurfaceView>.NewDirection {
        switch self {
        case .top: .up
        case .bottom: .down
        case .left: .left
        case .right: .right
        }
    }

    /// Determines which drop zone the cursor is in based on proximity to edges.
    ///
    /// Divides the view into four triangular regions by drawing diagonals from
    /// corner to corner. The drop zone is determined by which edge the cursor
    /// is closest to, creating natural triangular hit regions for each side.
    static func calculate(at point: CGPoint, in size: CGSize) -> TerminalSplitDropZone {
        let relX = point.x / size.width
        let relY = point.y / size.height

        let distToLeft = relX
        let distToRight = 1 - relX
        let distToTop = relY
        let distToBottom = 1 - relY

        let minDist = min(distToLeft, distToRight, distToTop, distToBottom)

        if minDist == distToLeft { return .left }
        if minDist == distToRight { return .right }
        if minDist == distToTop { return .top }
        return .bottom
    }

    @ViewBuilder
    func overlay(in geometry: GeometryProxy) -> some View {
        let overlayColor = Color.accentColor.opacity(0.3)

        switch self {
        case .top:
            VStack(spacing: 0) {
                Rectangle()
                    .fill(overlayColor)
                    .frame(height: geometry.size.height / 2)
                Spacer()
            }
        case .bottom:
            VStack(spacing: 0) {
                Spacer()
                Rectangle()
                    .fill(overlayColor)
                    .frame(height: geometry.size.height / 2)
            }
        case .left:
            HStack(spacing: 0) {
                Rectangle()
                    .fill(overlayColor)
                    .frame(width: geometry.size.width / 2)
                Spacer()
            }
        case .right:
            HStack(spacing: 0) {
                Spacer()
                Rectangle()
                    .fill(overlayColor)
                    .frame(width: geometry.size.width / 2)
            }
        }
    }
}
