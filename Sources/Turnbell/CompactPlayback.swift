import AppKit
import QuartzCore
import SwiftUI

struct CompactPlayback: Equatable {
    let player: MediaPlayer?
    let app: AppAudioSource?
}

/// All positions are in panel points. The camera starts at leadingWidth.
struct CompactNotchMetrics {
    static let agentSpacing: CGFloat = 5
    static let barsSize: CGFloat = 16

    let outerInset: CGFloat
    let agentMark: CGFloat
    let agentGroupWidth: CGFloat
    let playerSize: CGFloat
    let playerStart: CGFloat
    let playerHitStart: CGFloat
    let leadingWidth: CGFloat
    let trailingWidth: CGFloat
    let barsStart: CGFloat
    let width: CGFloat

    init(height: CGFloat, cameraWidth: CGFloat, activeProviders: Int, hasPlayback: Bool) {
        let attached = cameraWidth > 0
        // The attached silhouette has a six-point shoulder before its visible sidewall.
        outerInset = attached ? 12 : 6
        agentMark = min(18, max(14, height - 12))
        playerSize = min(26, max(16, height - 8)) // App icons include transparent artwork margins.
        let count = max(0, activeProviders)
        agentGroupWidth = CGFloat(count) * agentMark + CGFloat(max(0, count - 1)) * Self.agentSpacing
        let agentEnd = outerInset + agentGroupWidth
        let playerGap: CGFloat = 3
        playerStart = count == 0 ? outerInset - 1 : agentEnd + playerGap
        playerHitStart = count == 0 ? 0 : agentEnd + playerGap / 2

        if hasPlayback {
            leadingWidth = playerStart + playerSize + (attached ? 4 : 2)
            let barsInset: CGFloat = attached ? 8 : 2
            trailingWidth = barsInset + Self.barsSize + outerInset
            barsStart = leadingWidth + cameraWidth + barsInset
        } else {
            leadingWidth = count == 0 ? 0 : agentEnd + (attached ? 5 : outerInset)
            trailingWidth = 0
            barsStart = leadingWidth + cameraWidth
        }
        width = leadingWidth + cameraWidth + trailingWidth
    }

    func isSoundWing(_ x: CGFloat, in frame: CGRect) -> Bool {
        let local = x - frame.minX
        guard trailingWidth > 0, local >= 0, local < frame.width else { return false }
        return (local >= playerHitStart && local < leadingWidth) || local >= frame.width - trailingWidth
    }
}

struct PlayerMark: View {
    @Environment(\.notchAccent) private var accent
    let player: MediaPlayer?
    let size: CGFloat
    var app: AppAudioSource? = nil

    private static let icons: [MediaPlayer: NSImage] = {
        var result: [MediaPlayer: NSImage] = [:]
        for player in MediaPlayer.allCases {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: player.rawValue) {
                result[player] = NSWorkspace.shared.icon(forFile: app.path)
            }
        }
        return result
    }()

    private static let appIcons = NSCache<NSURL, NSImage>()

    private var icon: NSImage? {
        if let player { return Self.icons[player] }
        guard let app else { return nil }
        let key = app.url as NSURL
        if let cached = Self.appIcons.object(forKey: key) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: app.url.path)
        Self.appIcons.setObject(icon, forKey: key)
        return icon
    }

    var body: some View {
        Group {
            if let image = icon {
                Image(nsImage: image).resizable().renderingMode(.original)
                    .interpolation(.high).scaledToFit()
            } else {
                Image(systemName: player == nil ? "speaker.wave.2.fill" : "music.note")
                    .font(.system(size: size * 0.78, weight: .semibold)).foregroundStyle(accent)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Four 2-point bars with a centered baseline, as in Boring Notch's compact music view.
/// Core Animation keeps them moving in the nonactivating panel without waking SwiftUI each frame.
struct PlaybackBars: NSViewRepresentable {
    @Environment(\.notchAccent) private var accent
    @Environment(\.notchAnimatesPlayback) private var animatePlayback
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Style { case moving, resting, still }

    final class Spectrum: NSView {
        private let bars = (0..<4).map { _ in CALayer() }
        private let peaks: [[CGFloat]] = [
            [0.38, 0.94, 0.53, 0.71, 0.38],
            [0.88, 0.47, 1.00, 0.40, 0.88],
            [0.52, 0.83, 0.36, 1.00, 0.52],
            [0.72, 0.36, 0.90, 0.48, 0.72]
        ]
        private var style = Style.still
        private var applied: Style?

        override init(frame frameRect: CGRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            for bar in bars {
                bar.cornerRadius = 1
                layer?.addSublayer(bar)
            }
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (i, bar) in bars.enumerated() {
                bar.position = CGPoint(x: bounds.midX - 6 + CGFloat(i * 4), y: bounds.midY)
            }
            CATransaction.commit()
        }

        func setStyle(_ next: Style) {
            style = next
            updateBars()
        }

        func setTint(_ color: CGColor) {
            guard bars.first?.backgroundColor != color else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for bar in bars { bar.backgroundColor = color }
            CATransaction.commit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applied = nil
            updateBars()
        }

        private func updateBars() {
            let next = window == nil ? .still : style
            guard applied != next else { return }
            applied = next
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (i, bar) in bars.enumerated() {
                bar.removeAnimation(forKey: "playback")
                let height = next == .resting ? 3.5 : 14 * peaks[i][0]
                bar.bounds = CGRect(x: 0, y: 0, width: 2, height: height)
                if next == .moving {
                    let wave = CAKeyframeAnimation(keyPath: "bounds.size.height")
                    wave.values = peaks[i].map { NSNumber(value: Double(14 * $0)) }
                    wave.duration = [1.07, 1.31, 0.97, 1.19][i]
                    wave.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
                    wave.repeatCount = .infinity
                    bar.add(wave, forKey: "playback")
                }
            }
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Spectrum { Spectrum(frame: .zero) }
    func updateNSView(_ view: Spectrum, context: Context) {
        view.setTint(NSColor(accent).cgColor)
        view.setStyle(playing ? (animatePlayback && !reduceMotion ? .moving : .still) : .resting)
    }
}
