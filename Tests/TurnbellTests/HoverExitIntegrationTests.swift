import AppKit
import Testing
@testable import Turnbell

/// Run TEST_NOTCH_FULL_EXIT=1 swift test --filter menuPanelClosesAfterPhysicalExit on a notched Mac.
@Test(.enabled(if: ProcessInfo.processInfo.environment["TEST_NOTCH_FULL_EXIT"] == "1"))
@MainActor func menuPanelClosesAfterPhysicalExit() throws {
    let app = NSApplication.shared
    let originalPolicy = app.activationPolicy()
    app.setActivationPolicy(.accessory)
    defer { app.setActivationPolicy(originalPolicy) }
    let screen = try #require(NSScreen.screens.first { $0.cameraHousing != nil })
    let camera = try #require(screen.cameraHousing)
    let primary = try #require(NSScreen.screens.first)
    let savedCursor = try #require(CGEvent(source: nil)?.location)
    defer { CGWarpMouseCursorPosition(savedCursor) }
    let focus = try #require(NSWorkspace.shared.frontmostApplication?.processIdentifier)

    let history = (0..<8).map { _ in CompletionEvent.preview(.codex) }
    let full = NotchLayout(screen: screen, content: .activity, page: .activity, active: 0, recent: history.count).frame
    let outside = CGPoint(x: camera.midX, y: max(screen.frame.minY + 10, full.minY - 80))
    // Heading into the middle of the open panel tests its body, beyond the compact cutout.
    let inside = CGPoint(x: full.midX, y: full.midY)
    func move(to point: CGPoint) throws {
        let quartz = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
        try #require(CGWarpMouseCursorPosition(quartz) == .success)
    }
    func wait(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }
    try move(to: outside)
    var closes = 0
    var reopens = 0
    var controller: NotchPanelController?
    controller = NotchPanelController(onDismiss: {
        closes += 1
        controller?.hide()
    }, onShowActivity: { expanded in
        reopens += 1
        controller?.showHistory(history, fullHeight: expanded)
    }, onSettings: {}, readMenuBar: nil)
    defer { controller?.setEnabled(false); controller = nil }
    controller?.setEnabled(true)
    let panel = try #require(app.windows.first { $0.title == "Agent activity" && $0.isVisible })
    try #require(abs(panel.frame.height - camera.height) < 1)

    // This is the panel entry point used by the Dock/menu-bar Open Notch action.
    controller?.showHistory(history, fullHeight: true)
    wait(0.85)
    try #require(closes == 0 && abs(panel.frame.height - full.height) < 1)
    try move(to: inside)
    wait(0.27)
    try move(to: outside)
    wait(0.14)
    try move(to: inside)
    wait(0.45)
    try #require(closes == 0 && abs(panel.frame.height - full.height) < 1)
    #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == focus)

    // The reply composer calls makeKey on this same nonactivating panel.
    try #require(panel.canBecomeKey)
    panel.makeKey()
    wait(0.10)
    try #require(panel.isKeyWindow)
    #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == focus)
    try move(to: outside)
    wait(0.95)
    try #require(closes == 1 && abs(panel.frame.height - camera.height) < 1)
    #expect(!panel.isKeyWindow && !panel.canBecomeKey)
    // Lingering where the outgoing sheet used to be must not reopen it.
    try move(to: inside)
    wait(0.65)
    #expect(closes == 1 && reopens == 0 && abs(panel.frame.height - camera.height) < 1)
    #expect(abs(panel.frame.maxY - camera.maxY) < 1)
    #expect(!panel.isKeyWindow)
    #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == focus)
    print("Menu-opened panel reached", full.height, "points and settled at", panel.frame.height,
          "after exit. Reopen count:", reopens)
}
