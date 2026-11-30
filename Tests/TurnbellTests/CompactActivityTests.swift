import AppKit
import Testing
@testable import Turnbell

@Test func activityMarkAndCameraOpenActivityWhilePlayerAndBarsOpenSound() {
    for camera: CGFloat in [0, 185] {
        for count in 0...2 {
            for playing in [false, true] {
                let metrics = CompactNotchMetrics(height: 32, cameraWidth: camera,
                                                  activeProviders: count, hasPlayback: playing)
                // Secondary displays can have negative desktop coordinates; hit tests receive screen X.
                let frame = CGRect(x: -870, y: 500, width: metrics.width, height: 32)
                func sound(at localX: CGFloat) -> Bool {
                    metrics.isSoundWing(frame.minX + localX, in: frame)
                }
                if !playing {
                    #expect(!stride(from: CGFloat(0), through: frame.width, by: 0.5).contains { sound(at: $0) })
                    continue
                }
                #expect(!sound(at: -1))
                #expect(!sound(at: frame.width + 1))
                for index in 0..<count {
                    let left = metrics.outerInset + CGFloat(index) * (metrics.agentMark + CompactNotchMetrics.agentSpacing)
                    #expect(!sound(at: left + 0.1))
                    #expect(!sound(at: left + metrics.agentMark - 0.1))
                }
                if count > 0 {
                    let visualGap = metrics.playerStart - (metrics.outerInset + metrics.agentGroupWidth)
                    #expect((0...5).contains(visualGap))
                    #expect(!sound(at: metrics.playerHitStart - 0.1))
                    #expect(sound(at: metrics.playerHitStart + 0.1))
                }
                #expect(sound(at: metrics.playerStart + metrics.playerSize / 2))
                #expect(sound(at: metrics.barsStart + CompactNotchMetrics.barsSize / 2))
                if camera > 0 {
                    #expect(!sound(at: metrics.leadingWidth + 0.1))
                    #expect(!sound(at: metrics.leadingWidth + camera / 2))
                    #expect(!sound(at: metrics.leadingWidth + camera - 0.1))
                }
            }
        }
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
    for count in 0...2 {
        for playing in [false, true] {
            let layout = NotchLayout(screen: screen, content: .idle, page: .activity, active: count, recent: 0,
                                     hasPlayback: playing, activeProviders: count)
            if let camera = screen.cameraHousing {
                #expect(layout.frame.height == camera.height)
                #expect(abs(layout.frame.minX + layout.compact.leadingWidth - camera.minX) <= 0.5)
                #expect(abs(layout.frame.maxX - layout.compact.trailingWidth - camera.maxX) <= 0.5)
            } else {
                #expect(abs(layout.frame.midX - screen.frame.midX) <= 0.5)
            }
        }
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
