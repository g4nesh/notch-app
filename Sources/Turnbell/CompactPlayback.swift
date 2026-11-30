import AppKit
import QuartzCore
import SwiftUI

struct CompactPlayback: Equatable {
    let player: MediaPlayer?
    var playing: Bool
    var app: AppAudioSource? = nil
}

/// Provider marks sit to the left of the player. The camera and waveform keep their positions.
struct CompactNotchMetrics {
    let mark: CGFloat
    let wing: CGFloat
    let agentMark: CGFloat
    let agentWidth: CGFloat
    static let agentSpacing: CGFloat = 5

    init(height: CGFloat, activeProviders: Int = 0) {
        mark = min(26, max(14, height - 12))
        // Ten points of breathing room in the black body, plus its six-point outer shoulder.
        wing = mark + 10 + 6
        agentMark = min(18, mark)
        agentWidth = activeProviders == 0 ? 0 :
            16 + CGFloat(activeProviders) * agentMark + CGFloat(activeProviders - 1) * Self.agentSpacing
    }

    func width(camera: CGFloat, hasPlayback: Bool = true) -> CGFloat {
        camera + agentWidth + (hasPlayback ? 2 * wing : 0)
    }

    func isSoundWing(_ x: CGFloat, in frame: CGRect) -> Bool {
        let playerStart = frame.minX + agentWidth
        return (x >= playerStart && x < playerStart + wing) || x > frame.maxX - wing
    }
}

struct PlayerMark: View {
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
                    .font(.system(size: size * 0.78, weight: .semibold)).foregroundStyle(Color.notchBlue)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Four 2-point bars with a centered baseline, as in Boring Notch's compact music view.
/// Core Animation keeps them moving in the nonactivating panel without waking SwiftUI each frame.
struct PlaybackBars: NSViewRepresentable {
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
                bar.backgroundColor = NSColor(srgbRed: 0.42, green: 0.68, blue: 1, alpha: 1).cgColor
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
        view.setStyle(playing ? (reduceMotion ? .still : .moving) : .resting)
    }
}
