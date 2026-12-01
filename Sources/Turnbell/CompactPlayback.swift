import AppKit
import QuartzCore
import SwiftUI

struct CompactPlayback: Equatable {
    let player: MediaPlayer?
    let app: AppAudioSource?
}

/// Usable points beyond the physical camera edges, after allowing for the menu-item gutter.
struct CompactWingSpace: Equatable {
    let leading: CGFloat
    let trailing: CGFloat
    static let unrestricted = Self(leading: .infinity, trailing: .infinity)
}

enum CompactIndicator: Hashable {
    case agent(Int), player, bars

    var opensSound: Bool {
        switch self {
        case .agent: return false
        case .player, .bars: return true
        }
    }
}

/// Each glyph and its click target share one layout in panel coordinates.
struct CompactNotchMetrics {
    struct Placement {
        let indicator: CompactIndicator
        let start: CGFloat
        let size: CGFloat
        let hit: Range<CGFloat>
    }

    let placements: [Placement]
    let leadingWidth: CGFloat
    let trailingWidth: CGFloat
    let width: CGFloat

    private static func indicators(activeProviders: Int, hasPlayback: Bool, hasPlayerMark: Bool) -> [CompactIndicator] {
        let count = max(0, min(AgentSource.allCases.count, activeProviders))
        let agents = (0..<count).map(CompactIndicator.agent)
        guard hasPlayback else { return agents }
        return agents + (hasPlayerMark ? [.player, .bars] : [.bars])
    }

    init(height: CGFloat, cameraWidth: CGFloat, activeProviders: Int, hasPlayback: Bool,
         hasPlayerMark: Bool = true, wingSpace: CompactWingSpace = .unrestricted) {
        let indicators = Self.indicators(activeProviders: activeProviders, hasPlayback: hasPlayback,
                                         hasPlayerMark: hasPlayerMark)
        let attached = cameraWidth > 0
        let fit = Self.fit(indicators, height: height, attached: attached, space: wingSpace)
        let leading = fit?.leading ?? Wing.empty
        let trailing = fit?.trailing ?? Wing.empty
        leadingWidth = leading.width
        trailingWidth = trailing.width
        width = leading.width + cameraWidth + trailing.width
        placements = leading.placements(at: 0) + trailing.placements(at: leading.width + cameraWidth)
    }

    /// Size the visible tab around the marks. The parent window stays at least as wide as the camera.
    static func tab(belowCameraWidth cameraWidth: CGFloat, activeProviders: Int, hasPlayback: Bool,
                    hasPlayerMark: Bool) -> (metrics: Self, size: CGSize) {
        let marks = indicators(activeProviders: activeProviders, hasPlayback: hasPlayback, hasPlayerMark: hasPlayerMark)
        let sizes: [CGFloat] = marks.map { mark in
            switch mark {
            case .agent: return 13
            case .player: return 15
            case .bars: return 10
            }
        }
        let gap: CGFloat = 3
        let contentWidth = sizes.reduce(0, +) + gap * CGFloat(max(0, marks.count - 1))
        let waveOnly = marks == [.bars]
        let tabWidth = waveOnly ? 32 : contentWidth + 12
        let tabHeight: CGFloat = waveOnly ? 12 : (marks.contains(.player) ? 19 : 18)
        var x = (tabWidth - contentWidth) / 2
        let glyphs = zip(marks, sizes).map { mark, size in
            let glyph = Wing.Glyph(indicator: mark, size: size, start: x)
            x += size + gap
            return glyph
        }
        let row = Wing(glyphs: glyphs, width: tabWidth)
        return (Self(centering: row, belowCameraWidth: cameraWidth), CGSize(width: tabWidth, height: tabHeight))
    }

    private init(centering row: Wing, belowCameraWidth cameraWidth: CGFloat) {
        width = max(cameraWidth, row.width)
        leadingWidth = (width - cameraWidth) / 2
        trailingWidth = leadingWidth
        placements = row.placements(at: (width - row.width) / 2)
    }

    func isSoundWing(_ x: CGFloat, in frame: CGRect) -> Bool {
        let local = x - frame.minX
        return placements.contains { $0.indicator.opensSound && $0.hit.contains(local) }
    }

    private typealias Wings = (leading: Wing, trailing: Wing)

    private static func fit(_ indicators: [CompactIndicator], height: CGFloat, attached: Bool,
                            space: CompactWingSpace) -> Wings? {
        // At most four glyphs. Preserve their usual sides where possible and never split a glyph.
        // The animated bars can yield their spot to an agent or the actual player logo.
        let groups = indicators.contains(.player) ? [indicators, indicators.filter { $0 != .bars }] : [indicators]
        for group in groups {
            var best: Wings?
            var bestCost = Int.max
            for flips in 0..<(1 << group.count) {
                var left: [CompactIndicator] = [], right: [CompactIndicator] = []
                var cost = 0
                for (i, indicator) in group.enumerated() {
                    let moved = flips & (1 << i) != 0
                    if moved {
                        switch indicator {
                        case .agent: cost += 8
                        case .player: cost += 6
                        case .bars: cost += 4
                        }
                    }
                    let prefersLeading = indicator != .bars
                    let useLeading = moved ? !prefersLeading : prefersLeading
                    if useLeading { left.append(indicator) } else { right.append(indicator) }
                }
                guard cost < bestCost else { continue }
                for small in [false, true] {
                    let score = cost + (small ? 1 : 0)
                    guard score < bestCost,
                          let leading = Wing(left, leading: true, height: height, attached: attached,
                                             small: small, limit: space.leading),
                          let trailing = Wing(right, leading: false, height: height, attached: attached,
                                              small: small, limit: space.trailing) else { continue }
                    if score == 0 { return (leading, trailing) }
                    best = (leading, trailing)
                    bestCost = score
                    break
                }
            }
            if let best { return best }
        }
        return nil
    }

    private struct Wing {
        struct Glyph {
            let indicator: CompactIndicator
            let size: CGFloat
            let start: CGFloat
        }
        let glyphs: [Glyph]
        let width: CGFloat
        static let empty = Self(glyphs: [], width: 0)
        init(glyphs: [Glyph], width: CGFloat) { self.glyphs = glyphs; self.width = width }

        init?(_ indicators: [CompactIndicator], leading: Bool, height: CGFloat, attached: Bool,
              small: Bool, limit: CGFloat) {
            guard let first = indicators.first, let last = indicators.last else { self = .empty; return }
            let outermost = leading ? first : last
            let innermost = leading ? last : first
            let outer = (attached ? CGFloat(12) : 6) - (outermost == .player ? 1 : 0)
            let cameraInset: CGFloat
            switch innermost {
            case .agent: cameraInset = attached ? 5 : 6
            case .player: cameraInset = attached ? 4 : 2
            case .bars: cameraInset = attached ? 8 : 2
            }
            var marks: [Glyph] = []
            var length: CGFloat = 0
            for indicator in indicators {
                if let previous = marks.last {
                    let twoAgents = !indicator.opensSound && !previous.indicator.opensSound
                    length += twoAgents && !small ? 5 : 3
                }
                let size: CGFloat
                switch indicator {
                case .agent: size = small ? 14 : min(18, max(14, height - 12))
                case .player: size = small ? 18 : min(26, max(16, height - 8))
                case .bars: size = 16
                }
                marks.append(Glyph(indicator: indicator, size: size, start: length))
                length += size
            }
            let inner = min(cameraInset, max(2, limit - outer - length))
            let width = outer + length + inner
            guard width <= limit else { return nil }
            let startInset = leading ? outer : inner
            self.init(glyphs: marks.map { Glyph(indicator: $0.indicator, size: $0.size, start: startInset + $0.start) },
                      width: width)
        }

        func placements(at origin: CGFloat) -> [Placement] {
            var hitStart = origin
            return glyphs.enumerated().map { index, glyph in
                let start = origin + glyph.start
                let next = index + 1
                let hitEnd = next == glyphs.count ? origin + width
                    : origin + (glyph.start + glyph.size + glyphs[next].start) / 2
                let hit = hitStart..<hitEnd
                hitStart = hitEnd
                return Placement(indicator: glyph.indicator, start: start, size: glyph.size, hit: hit)
            }
        }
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
            // Shrink the existing animated layers for the miniature tab without restarting their clocks.
            let scale = min(1, min(bounds.width, bounds.height) / 16)
            for (i, bar) in bars.enumerated() {
                bar.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
                bar.position = CGPoint(x: bounds.midX + CGFloat(i * 4 - 6) * scale, y: bounds.midY)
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
