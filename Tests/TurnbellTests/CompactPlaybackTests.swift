import AppKit
import QuartzCore
import Testing
@testable import Turnbell

@Test func compactMediaFitsOutsideTheCameraAndInsideTheOutline() {
    for camera: CGFloat in [0, 185] {
        for height: CGFloat in [28, 32, 38] {
            for count in 0...2 {
                for playing in [false, true] where playing || count > 0 {
                    let metrics = CompactNotchMetrics(height: height, cameraWidth: camera,
                                                      activeProviders: count, hasPlayback: playing)
                    let bounds = CGRect(x: 0, y: 0, width: metrics.width, height: height)
                    let outline = NotchOutline(attached: camera > 0, expanded: false).path(in: bounds).cgPath
                    func checkGlyph(left: CGFloat, size: CGFloat) {
                        for x in [left, left + size] {
                            for y in [(height - size) / 2, (height + size) / 2] {
                                #expect(outline.contains(CGPoint(x: x, y: y)))
                            }
                        }
                        if camera > 0 {
                            #expect(left + size <= metrics.leadingWidth || left >= metrics.leadingWidth + camera)
                        }
                    }
                    #expect(metrics.placements.count == count + (playing ? 2 : 0))
                    for placement in metrics.placements { checkGlyph(left: placement.start, size: placement.size) }
                    if playing,
                       let player = metrics.placements.first(where: { $0.indicator == .player }),
                       let bars = metrics.placements.first(where: { $0.indicator == .bars }) {
                        let gap = bars.start - (player.start + player.size)
                        #expect(gap >= camera)
                        // An external display needs only normal inter-icon spacing.
                        if camera == 0 { #expect(gap <= 8) }
                    }
                    #expect(metrics.width - metrics.leadingWidth - metrics.trailingWidth == camera)
                }
            }
        }
    }
}

@Test func originalTwoAgentSpotifyAndWavePositionsStayPixelAligned() {
    // 0.9.3 and 0.10.0 place both providers and Spotify on the leading wing with the meter opposite.
    let metrics = CompactNotchMetrics(height: 32, cameraWidth: 185, activeProviders: 2, hasPlayback: true)
    #expect(metrics.leadingWidth == 84 && metrics.trailingWidth == 36 && metrics.width == 305)
    #expect(metrics.placements.map(\.indicator) == [.agent(0), .agent(1), .player, .bars])
    #expect(metrics.placements.map(\.start) == [12, 35, 56, 277])
    #expect(metrics.placements.map(\.size) == [18, 18, 24, 16])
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

@Test @MainActor func narrowMenuSlotFitsAllFourAnimatedBarsInEightPoints() throws {
    _ = NSApplication.shared
    let rect = CGRect(x: 0, y: 0, width: 8, height: 8)
    let window = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let spectrum = PlaybackBars.Spectrum(frame: rect)
    window.contentView = spectrum
    spectrum.setStyle(.moving)
    spectrum.layout()
    let bars = try #require(spectrum.layer?.sublayers)
    #expect(bars.count == 4)
    for bar in bars {
        let wave = try #require(bar.animation(forKey: "playback") as? CAKeyframeAnimation)
        let peaks = try #require(wave.values as? [NSNumber])
        let scale = bar.affineTransform().a
        #expect(scale == 0.5 && rect.contains(bar.frame))
        #expect(peaks.allSatisfy { CGFloat(truncating: $0) * scale <= rect.height })
    }
    #expect(zip(bars, bars.dropFirst()).allSatisfy { $0.frame.maxX < $1.frame.minX })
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
        media: media, audio: SystemAudio(observe: false), readMenuBar: nil)
    controller.setEnabled(true)
    defer { controller.setEnabled(false) }
    let window = try #require(app.windows.first { $0.title == "Agent activity" && !existing.contains($0.windowNumber) })
    let screen = try #require(window.screen)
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

    let running = ActivitySession(id: UUID(), source: .codex, project: "Fixture",
                                  sessionID: UUID().uuidString, startedAt: .now)
    for (state, sessions) in [("Paused", [ActivitySession]()), ("Stopped", [running])] {
        controller.updateActivities(sessions)
        func frame(playing: Bool) -> CGRect {
            NotchLayout(screen: screen, content: .idle, page: .activity, active: sessions.count, recent: 0,
                        hasPlayback: playing, activeProviders: sessions.count).frame
        }
        let quiet = frame(playing: false), wide = frame(playing: true)
        try #require(await wait(upTo: 1, for: { window.frame == quiet }))
        announce("Playing")
        let opened = try await wait(upTo: 1, for: { window.frame == wide })
        try #require(opened)
        announce(state)
        let closed = try await wait(upTo: 0.4, for: { window.frame == quiet })
        #expect(closed, "Retract on the player signal: \(state)")
    }
}
