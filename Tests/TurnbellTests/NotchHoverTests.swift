import AppKit
import Testing
@testable import Turnbell

@Test func hoverOpensAfterDwellAndClosesAfterGrace() {
    var hover = NotchHover()
    #expect(hover.action(inside: true, expanded: false, pinned: false, at: 0) == nil)
    #expect(hover.action(inside: true, expanded: false, pinned: false, at: 0.15) == .show)
    #expect(hover.action(inside: false, expanded: true, pinned: false, at: 1) == nil)
    #expect(hover.action(inside: true, expanded: true, pinned: false, at: 1.3) == nil)
    #expect(hover.action(inside: false, expanded: true, pinned: false, at: 2) == nil)
    #expect(hover.action(inside: false, expanded: true, pinned: false, at: 2.39) == .close)
}

@Test func pinnedPanelStaysOpenAndDismissalWaitsForPointerToLeave() {
    var hover = NotchHover()
    #expect(hover.action(inside: false, expanded: true, pinned: true, at: 0) == nil)
    #expect(hover.action(inside: false, expanded: true, pinned: true, at: 3) == nil)
    hover.requiresExit = true
    #expect(hover.action(inside: true, expanded: false, pinned: false, at: 4) == nil)
    #expect(hover.action(inside: true, expanded: false, pinned: false, at: 5) == nil)
    #expect(hover.action(inside: false, expanded: false, pinned: false, at: 6) == nil)
    #expect(hover.action(inside: true, expanded: false, pinned: false, at: 7) == nil)
    #expect(hover.action(inside: true, expanded: false, pinned: false, at: 7.2) == .show)
}

/// Opt-in because this checks the real pointer against a physical camera housing.
/// Run NOTCH_TEST_POINTER=1 swift test --filter realCameraHover.
@Test(.enabled(if: ProcessInfo.processInfo.environment["NOTCH_TEST_POINTER"] == "1"))
@MainActor func realCameraHoverOpensAndClosesWithoutActivation() throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let screen = try #require(NSScreen.screens.first { $0.cameraHousing != nil })
    let camera = try #require(screen.cameraHousing)
    let primary = try #require(NSScreen.screens.first)
    let saved = try #require(CGEvent(source: nil)?.location)
    let focusedPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
    defer { CGWarpMouseCursorPosition(saved) }
    let outside = CGPoint(x: camera.midX, y: primary.frame.maxY - camera.minY + 180)
    #expect(CGWarpMouseCursorPosition(outside) == .success)
    var shown = false
    var closed = false
    var controller: NotchPanelController?
    controller = NotchPanelController(onDismiss: {
        closed = true
        controller?.hide()
    }, onShowActivity: { pinned in
        shown = true
        #expect(!pinned)
        controller?.showHistory([], pinned: pinned)
    }, onSettings: {})
    defer { controller?.setEnabled(false); controller = nil }
    controller?.setEnabled(true)
    #expect(CGWarpMouseCursorPosition(CGPoint(x: camera.midX, y: primary.frame.maxY - camera.midY)) == .success)
    for _ in 0..<20 where !shown { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08)) }
    try #require(shown)
    #expect(controller?.lastHoverOpenedAt != nil)
    #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == focusedPID)
    #expect(CGWarpMouseCursorPosition(outside) == .success)
    for _ in 0..<20 where !closed { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08)) }
    #expect(closed)
}
