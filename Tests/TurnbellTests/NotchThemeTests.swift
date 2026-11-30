import AppKit
import SwiftUI
import Testing
@testable import Turnbell

@MainActor
struct NotchThemeTests {
    private func withDefaults(_ run: (UserDefaults) async throws -> Void) async rethrows {
        let name = "notch.theme.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try await run(defaults)
    }

    @Test func accentsAndMotionSurviveRelaunchAndResetTogether() async {
        await withDefaults { defaults in
            let theme = NotchTheme(defaults: defaults)
            #expect(theme.isDefault && theme.hex == "6BADFF")
            theme.animatePlayback = false
            #expect(!theme.isDefault)
            theme.pickerColor = Color(.sRGB, red: 1, green: 0, blue: 0.5)
            #expect(theme.hex == "FF0080")
            #expect(defaults.string(forKey: NotchTheme.preferenceKey) == "FF0080")
            let restored = NotchTheme(defaults: defaults)
            #expect(restored.hex == "FF0080" && !restored.animatePlayback)
            restored.reset()
            #expect(restored.isDefault && restored.animatePlayback)
            #expect(defaults.string(forKey: NotchTheme.preferenceKey) == nil)
            #expect(NotchTheme(defaults: defaults).isDefault)

            defaults.set("invalid", forKey: NotchTheme.preferenceKey)
            #expect(NotchTheme(defaults: defaults).isDefault)
            defaults.set("74d98f", forKey: NotchTheme.preferenceKey)
            #expect(NotchTheme(defaults: defaults).hex == "74D98F")
        }
    }

    @Test func darkSwatchesKeepTheirValueAndReadableForeground() async throws {
        try await withDefaults { defaults in
            let theme = NotchTheme(defaults: defaults)
            theme.pickerColor = .black
            #expect(theme.hex == "000000")
            let raw = try #require(NSColor(theme.pickerColor).usingColorSpace(.sRGB))
            #expect(raw.redComponent == 0 && raw.greenComponent == 0 && raw.blueComponent == 0)
            let lifted = try #require(theme.accentNSColor.usingColorSpace(.sRGB))
            // sRGB .537 is approximately .25 in linear light, a 6:1 contrast against black.
            #expect(abs(lifted.redComponent - 0.537) < 0.001)
            #expect(abs(lifted.greenComponent - lifted.redComponent) < 0.001)
            #expect(abs(lifted.blueComponent - lifted.redComponent) < 0.001)
            theme.pickerColor = NotchTheme.color(forHex: "00ff00")
            let bright = try #require(theme.accentNSColor.usingColorSpace(.sRGB))
            #expect(bright.redComponent == 0 && bright.greenComponent == 1 && bright.blueComponent == 0)
        }
    }

    @Test func mountedPlaybackBarsFollowNewAccentAndMotionWithoutRecreation() async throws {
        try await withDefaults { defaults in
            _ = NSApplication.shared
            let theme = NotchTheme(defaults: defaults)
            let frame = CGRect(x: 0, y: 0, width: 24, height: 20)
            let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            let host = NSHostingView(rootView: PlaybackBars(playing: true).notchTheme(theme))
            window.contentView = host
            host.frame = frame
            host.layoutSubtreeIfNeeded()
            @MainActor func spectrum(in view: NSView) -> PlaybackBars.Spectrum? {
                if let bars = view as? PlaybackBars.Spectrum { return bars }
                return view.subviews.lazy.compactMap { spectrum(in: $0) }.first
            }
            let view = try #require(spectrum(in: host))
            let bars = try #require(view.layer?.sublayers)
            #expect(bars.count == 4)
            theme.pickerColor = NotchTheme.color(forHex: "ABEE33")
            theme.animatePlayback = false
            let deadline = ProcessInfo.processInfo.systemUptime + 1
            func isNewColor(_ layer: CALayer) -> Bool {
                guard let cg = layer.backgroundColor, let color = NSColor(cgColor: cg)?.usingColorSpace(.sRGB) else { return false }
                return abs(color.redComponent - 171.0 / 255) < 0.001 &&
                    abs(color.greenComponent - 238.0 / 255) < 0.001 && abs(color.blueComponent - 0.2) < 0.001
            }
            while (!bars.allSatisfy(isNewColor) || bars.contains { $0.animation(forKey: "playback") != nil }),
                  ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 5_000_000)
                host.layoutSubtreeIfNeeded()
            }
            #expect(view === spectrum(in: host))
            #expect(bars.allSatisfy(isNewColor))
            #expect(bars.allSatisfy { $0.animation(forKey: "playback") == nil })
            #expect(Set(bars.map { $0.bounds.height }).count > 1)
        }
    }
}
