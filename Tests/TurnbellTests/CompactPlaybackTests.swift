import AppKit
import QuartzCore
import Testing
@testable import Turnbell

@Test func compactMediaFitsOutsideTheCameraAndInsideTheOutline() {
    let camera: CGFloat = 185
    for h: CGFloat in [28, 32, 38] {
        let metrics = CompactNotchMetrics(height: h)
        let frame = CGRect(x: 0, y: 0, width: metrics.width(camera: camera), height: h)
        let outline = NotchOutline(attached: true, expanded: false).path(in: frame).cgPath
        let leftCenter = CGPoint(x: metrics.wing / 2 + 2, y: h / 2)
        let rightCenter = CGPoint(x: frame.width - leftCenter.x, y: h / 2)
        for center in [leftCenter, rightCenter] {
            for x in [center.x - metrics.mark / 2, center.x + metrics.mark / 2] {
                for y in [center.y - metrics.mark / 2, center.y + metrics.mark / 2] {
                    #expect(outline.contains(CGPoint(x: x, y: y)))
                    #expect(metrics.isSoundWing(x, in: frame))
                }
            }
        }
        #expect(!metrics.isSoundWing(frame.midX, in: frame))
        #expect(frame.width - metrics.wing * 2 == camera)
    }
}

@Test @MainActor func compactPlaybackOnlyRunsAnimationsWhilePlaying() throws {
    _ = NSApplication.shared
    let rect = CGRect(x: 0, y: 0, width: 16, height: 16)
    let window = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let spectrum = PlaybackBars.Spectrum(frame: rect)
    window.contentView = spectrum
    let bars = try #require(spectrum.layer?.sublayers)
    #expect(bars.count == 4)
    spectrum.setStyle(.moving)
    let durations = bars.compactMap { $0.animation(forKey: "playback")?.duration }
    #expect(Set(durations).count == 4)
    spectrum.setStyle(.resting)
    #expect(bars.allSatisfy { $0.animation(forKey: "playback") == nil && $0.bounds.height == 3.5 })
    spectrum.setStyle(.still)
    #expect(bars.allSatisfy { $0.animation(forKey: "playback") == nil })
    #expect(Set(bars.map { $0.bounds.height }).count > 1)
}

/// Exercise the real window with synthetic player signals, without changing anyone's playback.
@Test(.enabled(if: ProcessInfo.processInfo.environment["NOTCH_TEST_PLAYBACK"] == "1"))
@MainActor func compactWindowRetractsOnPauseAndStop() async throws {
    let app = NSApplication.shared
    let existing = Set(app.windows.map(\.windowNumber))
    let client = MediaPlayerClient(running: { $0 == .spotify ? 42 : nil }, installed: { _ in nil },
        access: { _, _ in .ask }, read: { _, _ in nil }, send: { _, _, _ in })
    let media = MediaController(client: client, observe: false)
    let controller = NotchPanelController(onDismiss: {}, onShowActivity: { _ in }, onSettings: {},
        media: media, audio: SystemAudio(observe: false))
    controller.setEnabled(true)
    defer { controller.setEnabled(false) }
    let window = try #require(app.windows.first { $0.title == "Agent activity" && !existing.contains($0.windowNumber) })
    let idle = window.frame.size

    let screen = try #require(window.screen)
    let wide = NotchLayout(screen: screen, content: .idle, page: .activity, active: 0, recent: 0, hasPlayback: true).frame.size
    func wait(upTo seconds: Double, for condition: () -> Bool) async throws -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !condition(), ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        return condition()
    }
    func announce(_ state: String) {
        media.receive(["Player State": state, "Name": "Playback test"], from: .spotify)
    }

    for state in ["Paused", "Stopped"] {
        announce("Playing")
        let opened = try await wait(upTo: 1, for: { window.frame.size == wide })
        try #require(opened)
        announce(state)
        let closed = try await wait(upTo: 0.4, for: { window.frame.size == idle })
        #expect(closed, "Retract on the player signal: \(state)")
    }
}
