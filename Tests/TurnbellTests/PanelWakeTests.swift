import AppKit
import Testing
@testable import Turnbell

/// Exercises an actual panel and display link without moving the user's pointer or putting the Mac to sleep.
@Test @MainActor func panelRecoversAcrossSleepAndTemporaryDisplayLoss() async throws {
    let app = NSApplication.shared
    let existing = Set(app.windows.map(ObjectIdentifier.init))
    let screen = try #require(NSScreen.screens.first)
    var attached = [screen]
    let controller = NotchPanelController(onDismiss: {}, onShowActivity: { _ in }, onSettings: {},
        media: MediaController(observe: false), audio: SystemAudio(observe: false),
        availableScreens: { attached }, readMenuBar: nil)
    defer { controller.setEnabled(false) }
    controller.setEnabled(true)
    let panel = try #require(app.windows.first { $0.title == "Agent activity" && !existing.contains(ObjectIdentifier($0)) })
    let compact = NotchLayout(screen: screen, content: .idle, page: .activity, active: 0, recent: 0).frame
    let open = NotchLayout(screen: screen, content: .activity, page: .activity, active: 0, recent: 0).frame

    func wait(for predicate: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
        return predicate()
    }
    func announceDisplays() {
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: app)
    }

    // Close the lid during a resize. Late session and display events must not bring the panel back.
    for _ in 0..<3 {
        controller.showHistory([])
        controller.suspend()
        controller.suspend()
        controller.showHistory([])
        controller.showCompletion(.preview(.codex))
        announceDisplays()
        #expect(!panel.isVisible && !panel.canBecomeKey)
        controller.resume()
        controller.resume()
        #expect(panel.isVisible && !panel.canBecomeKey && panel.frame == compact)
    }

    controller.showHistory([])
    // Reconfiguring a screen at identical coordinates has to retire its old display link.
    for _ in 0..<8 { announceDisplays() }
    try #require(await wait { panel.frame == open })
    panel.setFrame(open.offsetBy(dx: 50, dy: -50), display: false)
    announceDisplays()
    try #require(await wait { panel.frame == open })

    // WindowServer can briefly report no displays. Also simulate a wake with no second screen-change event.
    attached = []
    announceDisplays()
    try #require(await wait { !panel.isVisible })
    controller.suspend()
    controller.resume()
    #expect(!panel.isVisible)
    attached = [screen]
    try #require(await wait { panel.isVisible && panel.frame == compact })
    controller.showHistory([])
    try #require(await wait { panel.frame == open && panel.canBecomeKey })

    // A wake must respect an explicit disable, including one chosen while suspended.
    controller.suspend()
    controller.setEnabled(false)
    controller.resume()
    announceDisplays()
    #expect(!panel.isVisible && !controller.isHoverEnabled)
    controller.setEnabled(true)
    #expect(panel.isVisible && panel.frame == compact)
}
