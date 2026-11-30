import AppKit
import Testing
@testable import Turnbell

@Test func activityMarkAndCameraOpenActivityWhilePlayerAndBarsOpenSound() {
    for count in 1...2 {
        let metrics = CompactNotchMetrics(height: 32, activeProviders: count)
        let frame = CGRect(x: 120, y: 0, width: metrics.width(camera: 185), height: 32)
        let playerStart = frame.minX + metrics.agentWidth
        #expect(!metrics.isSoundWing(frame.minX + metrics.agentWidth / 2, in: frame))
        #expect(metrics.isSoundWing(playerStart + metrics.wing / 2, in: frame))
        #expect(!metrics.isSoundWing(playerStart + metrics.wing + 92, in: frame))
        #expect(metrics.isSoundWing(frame.maxX - metrics.wing / 2, in: frame))
    }
}

/// Drives only this test's nonactivating panel and synthetic media client.
@Test @MainActor func compactRunningProvidersFollowActivityAndPlayback() async throws {
    let app = NSApplication.shared
    let previousWindows = Set(app.windows.map(ObjectIdentifier.init))
    let media = MediaController(client: .init(
        running: { $0 == .spotify ? 42 : nil }, installed: { _ in nil },
        access: { _, _ in .ask }, read: { _, _ in nil }, send: { _, _, _ in }
    ), observe: false)
    let controller = NotchPanelController(onDismiss: {}, onShowActivity: { _ in }, onSettings: {},
                                         media: media, audio: SystemAudio(observe: false))
    controller.setEnabled(true)
    defer { controller.setEnabled(false) }
    let panel = try #require(app.windows.first { $0.title == "Agent activity" && !previousWindows.contains(ObjectIdentifier($0)) })
    let screen = try #require(panel.screen)
    let idle = panel.frame
    func session(_ provider: AgentSource) -> ActivitySession {
        .init(id: UUID(), source: provider, project: "Fixture", sessionID: UUID().uuidString, startedAt: .now)
    }
    func waitForFrame(_ frame: CGRect) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while panel.frame != frame && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(12)) }
        try #require(panel.frame == frame)
        #expect(panel.isVisible && !panel.isKeyWindow)
    }
    func compactFrame(_ providers: Int, music: Bool = false) -> CGRect {
        NotchLayout(screen: screen, content: .idle, page: .activity, active: providers, recent: 0,
                    hasPlayback: music, activeProviders: providers).frame
    }
    let codex = session(.codex)
    let claude = session(.claude)
    let single = compactFrame(1)
    let both = compactFrame(2)
    #expect(single != idle)
    #expect(both.width > single.width)
    if screen.cameraHousing != nil {
        #expect(single.height == idle.height && single.maxX == idle.maxX)
        #expect(both.height == idle.height && both.maxX == idle.maxX)
        #expect(compactFrame(2, music: true).maxX == compactFrame(0, music: true).maxX)
    }
    controller.updateActivities([codex])
    try await waitForFrame(single)
    #expect(!panel.canBecomeKey)
    controller.updateActivities([codex, session(.codex)])
    try await waitForFrame(single)
    controller.updateActivities([codex, claude])
    try await waitForFrame(both)

    // Closing Activity and returning from sleep both restore the still-running providers.
    controller.showHistory([])
    controller.hide()
    try await waitForFrame(both)
    controller.suspend()
    #expect(!panel.isVisible)
    controller.updateActivities([claude])
    controller.resume()
    try await waitForFrame(single)

    // Music and agents can independently end in either order.
    media.receive(["Player State": "Playing", "Name": "Fixture"], from: .spotify)
    try await waitForFrame(compactFrame(1, music: true))
    controller.updateActivities([])
    try await waitForFrame(compactFrame(0, music: true))
    controller.updateActivities([codex, claude])
    try await waitForFrame(compactFrame(2, music: true))
    media.receive(["Player State": "Paused"], from: .spotify)
    try await waitForFrame(both)
    controller.updateActivities([])
    try await waitForFrame(idle)
}
