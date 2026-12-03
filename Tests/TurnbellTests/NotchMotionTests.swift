import CoreGraphics
import Foundation
import Testing
@testable import Turnbell

@Test func crowdedMenuUsesTheOriginalOpeningAndClosingTiming() {
    let originalCompact = CGSize(width: 279, height: 32), originalOpen = CGSize(width: 403, height: 195)
    let crowdedCompact = CGSize(width: 185, height: 32), crowdedOpen = CGSize(width: 403, height: 225)
    for opening in [true, false] {
        let oldStart = opening ? originalCompact : originalOpen, oldEnd = opening ? originalOpen : originalCompact
        let start = opening ? crowdedCompact : crowdedOpen, end = opening ? crowdedOpen : crowdedCompact
        let old = NotchResize(from: oldStart, velocity: .zero, target: oldEnd, began: 0, opening: opening)
        let adapted = NotchResize(from: start, velocity: .zero, target: end, began: 0, opening: opening,
                                  timingDistance: max(abs(oldEnd.width - oldStart.width), abs(oldEnd.height - oldStart.height)))
        for ms in stride(from: 0, through: 400, by: 5) {
            let t = Double(ms) / 1000, a = old.sample(at: t), b = adapted.sample(at: t)
            #expect(a.finished == b.finished)
            let widthPhase = (a.size.width - oldStart.width) / (oldEnd.width - oldStart.width)
            let heightPhase = (a.size.height - oldStart.height) / (oldEnd.height - oldStart.height)
            #expect(abs(b.size.width - (start.width + widthPhase * (end.width - start.width))) < 0.00001)
            #expect(abs(b.size.height - (start.height + heightPhase * (end.height - start.height))) < 0.00001)
        }
    }
}

@Test func inlineExpansionKeepsOneContinuousSidewallThroughTheMenuBoundary() {
    let compact = CGSize(width: 185, height: 32)
    for expanded in [CGSize(width: 403, height: 183), CGSize(width: 396, height: 91)] {
        for opening in [true, false] {
            let motion = NotchResize(from: opening ? compact : expanded, velocity: .zero,
                                     target: opening ? expanded : compact, began: 0, opening: opening)
            for ms in stride(from: 0, through: 360, by: 6) {
                let size = motion.sample(at: Double(ms) / 1000).size
                let path = NotchOutline.panelPath(in: CGRect(origin: .zero, size: size),
                                                  attached: true, headerHeight: compact.height)
                // At both ends of the menu bar the same x position is inside the notch.
                // A second shoulder, even a curved one, leaves the upper sample transparent.
                for x in [CGFloat(16), size.width - 16] {
                    #expect(path.contains(CGPoint(x: x, y: size.height - 16)))
                    if size.height >= 66 {
                        for depth: CGFloat in [31, 37, 38, 39, 46] {
                            #expect(path.contains(CGPoint(x: x, y: size.height - depth)))
                        }
                    }
                }
                #expect(path.contains(CGPoint(x: size.width / 2, y: size.height - 1)))
                #expect(!path.contains(CGPoint(x: 1, y: 1)))
            }
        }
    }
}

@Test func nativeMenuClicksPassThroughTheInlineSilhouette() {
    let safe = CGRect(x: 613, y: 944, width: 250, height: 38)
    let slack = CGRect(x: 869, y: 945, width: 32, height: 37)
    for width in stride(from: CGFloat(185), through: 430, by: 5) {
        let size = CGSize(width: width, height: 32 + (width - 185) * 0.65)
        let frame = CGRect(x: 755.5 - width / 2, y: 982 - size.height, width: width, height: size.height)
        let outline = NotchOutline.panelPath(in: CGRect(origin: .zero, size: size), attached: true, headerHeight: 32)
        let hit = NotchOutline.interactivePath(outline, frame: frame, menuHitArea: safe)
        #expect(hit.contains(CGPoint(x: width / 2, y: size.height - 15)))
        let item = CGPoint(x: slack.midX - frame.minX, y: slack.midY - frame.minY)
        #expect(!hit.contains(item))
        if width >= 320 {
            #expect(outline.contains(item))
            #expect(hit.contains(CGPoint(x: item.x, y: safe.minY - frame.minY - 1)))
        }
    }
}

@Test func collapsingForegroundClearsBeforeTheCardCanEscapeItsBackground() {
    let motion = NotchResize(from: CGSize(width: 403, height: 151), velocity: .zero,
                             target: CGSize(width: 277, height: 32), began: 0, opening: false)
    #expect(motion.collapsingOpacity(at: 0) == 1)
    #expect(motion.collapsingOpacity(at: 0.025) < 0.25)
    for ms in stride(from: 45, through: 125, by: 5) {
        #expect(motion.collapsingOpacity(at: Double(ms) / 1000) == 0)
    }
    #expect(motion.collapsingOpacity(at: 0.181) == 1)
}

@Test func hoverMorphStagesWidthAndHeightWithoutRecoil() {
    let compact = CGSize(width: 185, height: 32)
    let expanded = CGSize(width: 403, height: 326)
    for opening in [true, false] {
        let start = opening ? compact : expanded, end = opening ? expanded : compact
        let resize = NotchResize(from: start, velocity: .zero, target: end, began: 0, opening: opening)
        let halfway = resize.sample(at: opening ? 0.175 : 0.1425)
        let widthTravel = (halfway.size.width - start.width) / (end.width - start.width)
        let heightTravel = (halfway.size.height - start.height) / (end.height - start.height)
        #expect(opening ? widthTravel > heightTravel : heightTravel > widthTravel)
        var previous = start
        for ms in stride(from: 2, through: 360, by: 2) {
            let next = resize.sample(at: Double(ms) / 1000).size
            #expect(opening ? next.width >= previous.width : next.width <= previous.width)
            #expect(opening ? next.height >= previous.height : next.height <= previous.height)
            previous = next
        }
        let settled = resize.sample(at: opening ? 0.355 : 0.290)
        #expect(settled.finished && settled.size == end && settled.velocity == .zero)
    }
}

@Test func playbackWingsMoveWithoutVerticalTravel() {
    let bare = CGSize(width: 185, height: 32), wings = CGSize(width: 257, height: 32)
    let growth = NotchResize(from: bare, velocity: .zero, target: wings, began: 0, opening: true, playbackOnly: true)
    let partial = growth.sample(at: 0.1)
    #expect(partial.size.width > bare.width && partial.size.width < wings.width)
    #expect(partial.size.height == bare.height && partial.velocity.height == 0)
    #expect(growth.sample(at: 0.161).finished)
    let reversal = NotchResize(from: partial.size, velocity: partial.velocity, target: bare, began: 0.1, opening: false, playbackOnly: true)
    #expect(reversal.sample(at: 0.1).size == partial.size)
    #expect(reversal.sample(at: 0.1).velocity == partial.velocity)
    #expect(reversal.sample(at: 0.19).velocity.width < 0)
    #expect(reversal.sample(at: 0.241).size == bare)
}
