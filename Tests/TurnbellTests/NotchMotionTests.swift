import CoreGraphics
import Foundation
import Testing
@testable import Turnbell

@Test func compactAudioTabLeavesTheDesktopVisibleBesideTheWaveform() {
    for overhang: CGFloat in [0, 6] {
        let depth = 12 + overhang
        let rect = CGRect(x: 0, y: 0, width: 185, height: 32 + depth)
        var outline = NotchOutline(attached: true, expanded: false)
        outline.tab = CGSize(width: 32, height: depth)
        let path = outline.path(in: rect).cgPath
        let inkY = rect.maxY - 6
        #expect(path.contains(CGPoint(x: rect.midX, y: inkY)))
        for side: CGFloat in [-1, 1] {
            #expect(!path.contains(CGPoint(x: rect.midX + side * 17, y: inkY)))
            #expect(!path.contains(CGPoint(x: rect.midX + side * 28, y: 32.5)))
            #expect(path.contains(CGPoint(x: rect.midX + side * 28, y: 31.5)))
        }
    }
}

@Test func changingCompactSourcesResizesTheTabWithAStationaryWindow() {
    let frame = CGSize(width: 185, height: 51)
    let narrow = CGSize(width: 40, height: 19), wide = CGSize(width: 72, height: 19)
    let transition = NotchResize(from: frame, velocity: .zero, target: frame, began: 0,
                                 opening: true, playbackOnly: true, fromTab: narrow, targetTab: wide)
    #expect(transition.sample(at: 0).tab == narrow)
    let midway = transition.sample(at: 0.08)
    #expect(midway.size == frame && midway.tab.width > narrow.width && midway.tab.width < wide.width)
    #expect(!midway.finished && transition.sample(at: 0.2).tab == wide && transition.sample(at: 0.2).finished)
}

@Test func crowdedMenuUsesTheOriginalOpeningAndClosingTiming() {
    let originalCompact = CGSize(width: 279, height: 32), originalOpen = CGSize(width: 403, height: 195)
    let crowdedCompact = CGSize(width: 185, height: 62), crowdedOpen = CGSize(width: 403, height: 225)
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

@Test func transparentMenuCutoutPreservesTheConnectedCenterAndWideBody() {
    let camera = CGRect(x: 663, y: 950, width: 185, height: 32)
    let band = NotchMenuBand(camera: camera, bottom: 944, space: .init(leading: 50, trailing: 15))
    for width in stride(from: CGFloat(185), through: 405, by: 4) {
        let frame = CGRect(x: camera.midX - width / 2, y: 982 - width / 2, width: width, height: width / 2)
        let shape = CGPath(rect: CGRect(origin: .zero, size: frame.size), transform: nil)
        let mask = band.mask(shape, in: frame)
        func painted(_ x: CGFloat, _ y: CGFloat) -> Bool {
            mask.contains(CGPoint(x: x - frame.minX, y: y - frame.minY))
        }
        #expect(!painted(870, 945) && !painted(885, 960) && !painted(900, 981))
        #expect(painted(camera.midX, 981) && painted(camera.midX, band.bottom - 1))
        #expect(painted(frame.maxX - 2, band.bottom - 12))
    }
}

@Test func onlyTheMenuStripeLosesWidthDuringAnAnchoredExpansion() {
    let camera = CGRect(x: 663, y: 950, width: 185, height: 32)
    let slack = CGRect(x: 869, y: 945, width: 32, height: 37)
    let band = NotchMenuBand(camera: camera, bottom: 944, space: .init(leading: 130, trailing: 15))
    for width in stride(from: CGFloat(185), through: 430, by: 1) {
        let proposed = CGRect(x: camera.midX - width / 2, y: camera.maxY - 75, width: width, height: 75)
        let stripe = band.clearRect(in: proposed)
        #expect(stripe.maxY == camera.maxY && stripe.minY == band.bottom)
        #expect(!stripe.intersects(slack) && stripe.maxX <= slack.minX - 6)
        #expect(stripe.contains(camera))
        let body = CGRect(x: proposed.minX, y: proposed.minY, width: proposed.width, height: band.bottom - proposed.minY)
        #expect(body.width == width && !body.intersects(slack))
    }
    #expect(band.clearRect(in: CGRect(x: 300, y: 650, width: 100, height: 30)).isNull)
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
