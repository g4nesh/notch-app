import AppKit
import QuartzCore
import Testing
@testable import Turnbell

@Test func compactMediaFitsOutsideTheCameraAndInsideTheOutline() {
    let camera: CGFloat = 185
    for h: CGFloat in [28, 32, 38] {
        let metrics = CompactPlaybackMetrics(height: h)
        let frame = CGRect(x: 0, y: 0, width: metrics.width(camera: camera), height: h)
        let outline = NotchOutline(attached: true, expanded: false).path(in: frame).cgPath
        let leftCenter = CGPoint(x: metrics.wing / 2 + 2, y: h / 2)
        let rightCenter = CGPoint(x: frame.width - leftCenter.x, y: h / 2)
        for center in [leftCenter, rightCenter] {
            for x in [center.x - metrics.mark / 2, center.x + metrics.mark / 2] {
                for y in [center.y - metrics.mark / 2, center.y + metrics.mark / 2] {
                    #expect(outline.contains(CGPoint(x: x, y: y)))
                    #expect(metrics.isWing(x, in: frame))
                }
            }
        }
        #expect(!metrics.isWing(frame.midX, in: frame))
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
