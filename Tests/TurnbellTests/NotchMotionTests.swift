import Foundation
import Testing
@testable import Turnbell

@Test func changingMenuAnchorsKeepsEveryIntermediateFrameClearOfSlack() {
    let camera = CGRect(x: 663, y: 950, width: 185, height: 32)
    let slack = CGRect(x: 869, y: 945, width: 32, height: 37)
    let band = NotchMenuBand(camera: camera, bottom: 944, space: .init(leading: 130, trailing: 15))
    var tops: [CGFloat] = []
    for width in stride(from: CGFloat(430), through: 82, by: -1) {
        let proposed = CGRect(x: camera.midX - width / 2, y: 875, width: width, height: 75)
        let frame = band.constrain(proposed, belowMenuBar: true, tucked: true)
        #expect(!frame.intersects(slack))
        tops.append(frame.maxY)
        // Also covers the short band between the physical camera bottom and the system menu bottom.
        let inline = band.constrain(proposed, belowMenuBar: false, tucked: false)
        #expect(inline.maxX <= slack.minX - 6)
    }
    #expect(tops.first == band.bottom - 4 && tops.last == camera.minY)
    #expect(zip(tops, tops.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 < 1 })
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
