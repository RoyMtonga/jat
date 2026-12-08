import AppKit
import Testing
@testable import Ghostty

@MainActor
struct TerminalFloatingPaneTests {
    @Test func floatingLeafRetainsOriginalSplitAndSurfaceIdentity() throws {
        let left = MockView()
        let floating = MockView()
        let right = MockView()
        let branch = SplitTree<MockView>.Node.Split(
            direction: .horizontal, ratio: 0.37, left: .leaf(view: left),
            right: .split(.init(direction: .vertical, ratio: 0.6, left: .leaf(view: floating), right: .leaf(view: right)))
        )
        let root = SplitTree<MockView>.Node.split(branch)

        let projected = try #require(TerminalDockedPaneLayout(root, excluding: [floating.id]))
        guard case let .split(source, .leaf(projectedLeft), .leaf(projectedRight)) = projected else {
            Issue.record("Expected the docked leaves on either side of the original split")
            return
        }
        #expect(source == branch)
        #expect(projectedLeft === left)
        #expect(projectedRight === right)

        let restored = try #require(TerminalDockedPaneLayout(root, excluding: []))
        guard case let .split(_, _, .split(_, .leaf(restoredSurface), _)) = restored else {
            Issue.record("Expected the floating pane to return to its former split")
            return
        }
        #expect(restoredSurface === floating)
    }

    @Test func clampingFitsPaneToResizedWorkspace() {
        let proposed = CGRect(x: 900, y: -60, width: 150, height: 600)
        #expect(TerminalFloatingPane.clamped(proposed, in: CGSize(width: 800, height: 500))
                == CGRect(x: 480, y: 0, width: 320, height: 500))
        #expect(TerminalFloatingPane.clamped(proposed, in: CGSize(width: 200, height: 100))
                == CGRect(x: 0, y: 0, width: 200, height: 100))
    }

    @Test func floatingStartsNearOriginalPane() {
        let source = CGRect(x: 400, y: 30, width: 500, height: 400)
        let area = CGSize(width: 1_000, height: 600)
        let frame = TerminalFloatingPane.initialFrame(from: source, in: area)

        #expect(frame.origin == source.origin)
        #expect(frame.width < source.width)
        #expect(frame.height < source.height)
    }
}
