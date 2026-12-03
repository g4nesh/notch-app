import AppKit
import Testing
@testable import Turnbell

@Test func hoverOpensAfterDwellAndClosesAfterGrace() {
    var hover = NotchHover()
    #expect(hover.action(inside: true, expanded: false, at: 0) == nil)
    #expect(hover.action(inside: true, expanded: false, at: 0.15) == .show)
    #expect(hover.action(inside: false, expanded: true, at: 1) == nil)
    #expect(hover.action(inside: true, expanded: true, at: 1.3) == nil)
    #expect(hover.action(inside: false, expanded: true, at: 2) == nil)
    #expect(hover.action(inside: false, expanded: true, at: 2.39) == .close)
}

@Test func menuOpeningWaitsForEntryThenClosesOnExit() {
    var hover = NotchHover(waitingForEntry: true)
    #expect(hover.action(inside: false, expanded: true, at: 0) == nil)
    #expect(hover.action(inside: false, expanded: true, at: 1.8) == nil)
    #expect(hover.action(inside: true, expanded: true, at: 2) == nil)
    #expect(hover.action(inside: false, expanded: true, at: 3.2) == nil)
    #expect(hover.action(inside: false, expanded: true, at: 3.45) == .close)
    var unattended = NotchHover(waitingForEntry: true)
    #expect(unattended.action(inside: false, expanded: true, at: 0) == nil)
    #expect(unattended.action(inside: false, expanded: true, at: 2.6) == .close)
    hover.requiresExit = true
    #expect(hover.action(inside: true, expanded: false, at: 4) == nil)
    #expect(hover.action(inside: true, expanded: false, at: 5) == nil)
    #expect(hover.action(inside: false, expanded: false, at: 6) == nil)
    #expect(hover.action(inside: true, expanded: false, at: 7) == nil)
    #expect(hover.action(inside: true, expanded: false, at: 7.2) == .show)
}

@Test func resizingReversesWithoutAJumpAndSettles() {
    let small = CGSize(width: 218, height: 36)
    let large = CGSize(width: 420, height: 210)
    let open = NotchResize(from: small, velocity: .zero, target: large, began: 1, opening: true)
    let midway = open.sample(at: 1.08)
    #expect(midway.size.width > small.width && midway.size.width < large.width)
    let close = NotchResize(from: midway.size, velocity: midway.velocity, target: small,
                            began: 1.08, opening: false)
    let handoff = close.sample(at: 1.08)
    #expect(abs(handoff.size.height - midway.size.height) < 0.0001)
    #expect(abs(handoff.velocity.height - midway.velocity.height) < 0.0001)
    #expect(close.sample(at: 2).size == small)
    #expect(close.sample(at: 2).finished)
}

@Test @MainActor func hoverUsesLessSpaceForLongHistory() throws {
    let screen = try #require(NSScreen.screens.first)
    func layout(recent: Int, hover: Bool) -> CGRect {
        NotchLayout(screen: screen, content: .activity, page: .activity,
                    active: 0, recent: recent, hoverPreview: hover).frame
    }
    let hover = layout(recent: 30, hover: true)
    let pinned = layout(recent: 30, hover: false)
    #expect(pinned.height - hover.height == 76)
    #expect(pinned.midX == hover.midX)
    #expect(pinned.maxY == hover.maxY)
    #expect(layout(recent: 0, hover: true) == layout(recent: 0, hover: false))
}

@Test @MainActor func expandedPagesFitTheirContentAndKeepTheCameraAnchor() throws {
    let screen = try #require(NSScreen.screens.first)
    func layout(_ page: NotchPage, shelfCount: Int = 0, measured: CGFloat? = nil) -> NotchLayout {
        NotchLayout(screen: screen, content: .activity, page: page, active: 0, recent: 0,
                    hoverPreview: true, shelfCount: shelfCount, measuredBodyHeight: measured)
    }
    let sound = layout(.sound, measured: 91)
    #expect(layout(.sound, measured: 110).frame.height - sound.frame.height == 19)
    let shortApps = layout(.apps, measured: 75)
    #expect(layout(.apps, measured: 400).frame.height - shortApps.frame.height == 79)

    let single = layout(.shelf, shelfCount: 1)
    let three = layout(.shelf, shelfCount: 3)
    #expect(three.frame.height - single.frame.height == 2 * (ShelfLayout.rowHeight + ShelfLayout.rowGap))
    #expect(layout(.shelf, shelfCount: 10).frame == layout(.shelf, shelfCount: 4).frame)
    #expect(layout(.shelf, shelfCount: 0).frame.height < three.frame.height)
    #expect(sound.frame.midX == three.frame.midX && sound.frame.maxY == three.frame.maxY)

    #expect(sound.openingOpacity(at: CGSize(width: sound.frame.width - 48, height: sound.frame.height)) == 0)
    #expect(sound.openingOpacity(at: CGSize(width: sound.frame.width - 24, height: sound.frame.height)) == 0.5)
    #expect(sound.openingOpacity(at: sound.frame.size) == 1)
    let reminder = NotchLayout(screen: screen, content: .completion(.preview(.codex)), page: .activity,
                               active: 0, recent: 0, wingSpace: .init(leading: 0, trailing: 0))
    let targetWidth = reminder.frame.width
    #expect(reminder.openingOpacity(at: CGSize(width: targetWidth, height: reminder.headerHeight - 20)) == 0)
    #expect(reminder.openingOpacity(at: CGSize(width: targetWidth, height: reminder.headerHeight - 10)) == 0.5)
    #expect(reminder.openingOpacity(at: reminder.frame.size) == 1)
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
        controller?.showHistory([], fullHeight: pinned)
    }, onSettings: {}, readMenuBar: nil)
    defer { controller?.setEnabled(false); controller = nil }
    // Sample the native window itself so an opacity-only or instant resize fails.
    func sampleFrames(for duration: TimeInterval, window: NSWindow) -> [CGRect] {
        var frames: [CGRect] = []
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.009))
            frames.append(window.frame)
        }
        return frames
    }
    controller?.setEnabled(true)
    let window = try #require(app.windows.first { $0.title == "Agent activity" && $0.isVisible })
    let originalFrame = window.frame
    #expect(CGWarpMouseCursorPosition(CGPoint(x: camera.midX, y: primary.frame.maxY - camera.midY)) == .success)
    var opening = sampleFrames(for: 1.05, window: window)
    for _ in 0..<20 where !shown {
        opening.append(contentsOf: sampleFrames(for: 0.08, window: window))
    }
    try #require(shown)
    opening.append(contentsOf: sampleFrames(for: 0.36, window: window))
    #expect(controller?.lastHoverOpenedAt != nil)
    #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == focusedPID)
    #expect(CGWarpMouseCursorPosition(outside) == .success)
    let closing = sampleFrames(for: 1.30, window: window)
    #expect(closed)
    let expanded = try #require(opening.last)
    try #require(expanded.height > originalFrame.height + 45)
    #expect(closing.last == originalFrame)
    #expect((opening + closing).allSatisfy { abs($0.maxY - originalFrame.maxY) < 1.1 })
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        let between = (originalFrame.height + 1)..<(expanded.height - 1)
        let intermediates = [opening, closing].map { frames in
            Set(frames.map { Int($0.height.rounded()) }.filter { between.contains(CGFloat($0)) }).count
        }
        print("Intermediate native notch heights (open/close):", intermediates)
        #expect(intermediates.allSatisfy { $0 >= 5 })
    }
}
