import CoreGraphics
import Testing
@testable import Turnbell

@Test func collapsingPanelOnlyAcceptsHoverAtTheCompactNotch() {
    let open = CGRect(x: 300, y: 465, width: 400, height: 235)
    let compact = CGRect(x: 400, y: 668, width: 200, height: 32)
    let pointInOutgoingPanel = CGPoint(x: 500, y: 620)
    let compactHover = NotchHover.activationFrame(for: .idle, presented: open, target: compact,
                                                 unnotchedScreenTop: nil)
    #expect(!compactHover.contains(pointInOutgoingPanel))
    #expect(compactHover.contains(CGPoint(x: compact.midX, y: compact.midY)))
    let interactive = NotchHover.activationFrame(for: .activity, presented: open, target: compact,
                                                unnotchedScreenTop: nil)
    #expect(interactive.contains(pointInOutgoingPanel))

    let handle = CGRect(x: 472, y: 656, width: 56, height: 13)
    let topEdge = NotchHover.activationFrame(for: .idle, presented: open, target: handle,
                                            unnotchedScreenTop: 700)
    #expect(topEdge.contains(CGPoint(x: handle.midX, y: 699)))
    #expect(!topEdge.contains(pointInOutgoingPanel))
}

@Test func briefCrossingsCancelHoverAndExit() {
    var hover = NotchHover()
    #expect(hover.action(inside: true, expanded: false, pinned: false, at: 0) == nil)
    #expect(hover.action(inside: false, expanded: false, pinned: false, at: 0.10) == nil)
    #expect(hover.action(inside: true, expanded: false, pinned: false, at: 0.20) == nil)
    #expect(hover.action(inside: true, expanded: false, pinned: false, at: 0.32) == .show)
    #expect(hover.action(inside: false, expanded: true, pinned: false, at: 0.40) == nil)
    #expect(hover.action(inside: true, expanded: true, pinned: false, at: 0.60) == nil)
    #expect(hover.action(inside: false, expanded: true, pinned: false, at: 0.70) == nil)
    #expect(hover.action(inside: false, expanded: true, pinned: false, at: 0.94) == .close)
}
