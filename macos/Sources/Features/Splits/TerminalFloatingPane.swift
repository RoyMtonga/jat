import SwiftUI

struct TerminalFloatingPane: Codable, Equatable {
    var frame: CGRect?
    var minimized = false
    var order: Int

    static func clamped(_ frame: CGRect, in area: CGSize) -> CGRect {
        let width = min(max(320, frame.width), area.width)
        let height = min(max(200, frame.height), area.height)
        return CGRect(
            x: min(max(0, frame.minX), area.width - width),
            y: min(max(0, frame.minY), area.height - height),
            width: width, height: height
        )
    }

    static func initialFrame(from source: CGRect?, in area: CGSize) -> CGRect {
        if let source, !source.isEmpty {
            let size = CGSize(width: source.width * 0.88, height: source.height * 0.88)
            return clamped(CGRect(origin: source.origin, size: size), in: area)
        }
        let width = min(600, area.width * 0.66)
        let height = min(420, area.height * 0.66)
        return clamped(CGRect(x: (area.width - width) / 2, y: (area.height - height) / 2,
                              width: width, height: height), in: area)
    }
}

/// Each visible branch retains the node it came from, even when filtering
/// floating leaves collapses its children elsewhere in the tree.
indirect enum TerminalDockedPaneLayout<Surface: NSView & Codable & Identifiable> {
    typealias Node = SplitTree<Surface>.Node

    case leaf(Surface)
    case split(Node.Split, Self, Self)

    init?(_ node: Node, excluding ids: Set<Surface.ID>) {
        switch node {
        case .leaf(let surface):
            guard !ids.contains(surface.id) else { return nil }
            self = .leaf(surface)
        case .split(let split):
            let left = Self(split.left, excluding: ids)
            let right = Self(split.right, excluding: ids)
            switch (left, right) {
            case let (left?, right?): self = .split(split, left, right)
            case let (left?, nil): self = left
            case let (nil, right?): self = right
            case (nil, nil): return nil
            }
        }
    }

    var firstSurface: Surface {
        switch self {
        case .leaf(let surface): surface
        case .split(_, let left, _): left.firstSurface
        }
    }
}

enum TerminalPaneCoordinates {
    static let workspace = "TerminalFloatingPaneWorkspace"
}

struct TerminalDockedPaneBounds: PreferenceKey {
    static var defaultValue: [UUID: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [UUID: Anchor<CGRect>], nextValue: () -> [UUID: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct TerminalFloatingPanel: View {
    @EnvironmentObject private var ghostty: Ghostty.App
    @Environment(\.ghosttyLastFocusedSurface) private var lastFocusedSurface
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var surface: Ghostty.SurfaceView

    let width: CGFloat
    let opacity: Double
    let action: (TerminalPaneCommand) -> Void
    let focus: () -> Void
    let move: (DragGesture.Value, Bool) -> Void
    let resize: (DragGesture.Value, Bool) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        VStack(spacing: 0) {
            TerminalPaneHeader(
                surfaceView: surface, width: width,
                isActive: lastFocusedSurface?.value === surface, isZoomed: false,
                commands: [.dock, .minimize, .close], move: move, focus: focus, action: action
            )
            .modifier(TerminalPaneChromeFade(opacity: opacity, reduceMotion: reduceMotion))

            Ghostty.InspectableSurface(surfaceView: surface, isSplit: true, showsGrabHandle: false)
        }
        .background(ghostty.config.backgroundColor)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.primary.opacity(0.14), lineWidth: 1)
                .modifier(TerminalPaneChromeFade(opacity: opacity, reduceMotion: reduceMotion))
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 8))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named(TerminalPaneCoordinates.workspace))
                        .onChanged { resize($0, false) }
                        .onEnded { resize($0, true); focus() }
                )
                .help("Resize floating pane")
                .accessibilityHidden(true)
        }
        .shadow(color: .black.opacity(0.23), radius: 13, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Floating terminal pane")
    }
}

struct TerminalMinimizedPaneBar: View {
    let surfaces: [Ghostty.SurfaceView]
    let restore: (Ghostty.SurfaceView) -> Void

    @State private var tools: [UUID: TerminalTabActivity.Tool] = [:]

    var body: some View {
        GeometryReader { viewport in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(surfaces, id: \.id) { surface in
                        TerminalMinimizedPaneChip(surface: surface, tool: tools[surface.id]) {
                            restore(surface)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .frame(minWidth: viewport.size.width, alignment: .trailing)
                .frame(height: 32)
            }
            .scrollIndicators(.hidden)
        }
        .frame(height: 32)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Minimized panes")
        .task(id: surfaces.map(\.id)) {
            while !Task.isCancelled {
                let terminals = Set(surfaces.compactMap { $0.surfaceModel?.ttyName?.split(separator: "/").last.map(String.init) })
                let snapshot = await TerminalTabActivity.shared.snapshot(
                    terminals: TerminalController.activityTerminals.union(terminals)
                )
                guard !Task.isCancelled else { return }
                var updated: [UUID: TerminalTabActivity.Tool] = [:]
                for surface in surfaces {
                    if let tty = surface.surfaceModel?.ttyName?.split(separator: "/").last.map(String.init),
                       let tool = snapshot.foregroundTools[tty]?.tool {
                        updated[surface.id] = tool
                    }
                }
                if updated != tools { tools = updated }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }
}

private struct TerminalMinimizedPaneChip: View {
    @ObservedObject var surface: Ghostty.SurfaceView
    let tool: TerminalTabActivity.Tool?
    let restore: () -> Void

    var body: some View {
        let title = surface.title.isEmpty ? "Terminal" : surface.title
        Button(action: restore) {
            HStack(spacing: 6) {
                TerminalToolIcon(tool: tool)
                Text(title)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .frame(maxWidth: 168)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Restore \(title)")
        .help("Restore \(title)")
    }
}
