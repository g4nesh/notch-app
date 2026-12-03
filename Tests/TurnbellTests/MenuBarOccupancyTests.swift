import ApplicationServices
import Foundation
import Testing
@testable import Turnbell

struct MenuBarOccupancyTests {
    private let menu = Int(CGWindowLevelForKey(.mainMenuWindow))
    private let status = Int(CGWindowLevelForKey(.statusWindow))

    private func measure(_ windows: [MenuBarOccupancy.Window], titles: [CGRect]?,
                         display: CGRect = CGRect(x: 0, y: 0, width: 1512, height: 982),
                         camera: CGRect = CGRect(x: 663, y: 0, width: 185, height: 32),
                         menuBarUnavailable: Bool = false) -> MenuBarOccupancy.Measurement {
        MenuBarOccupancy(displayBounds: display, cameraBounds: camera, minimumHeight: 32, menuOwnerPID: nil,
                          menuBarUnavailable: menuBarUnavailable)
            .measure(windows: windows, menuItems: titles)
    }

    @Test func slackLeavesFifteenPointsAfterTheGutter() {
        let geometry = measure([
            .init(level: menu, frame: CGRect(x: 0, y: 0, width: 1512, height: 37), isWindowServer: true),
            .init(level: status, frame: CGRect(x: 869, y: 0, width: 32, height: 37)),
            .init(level: status + 1, frame: CGRect(x: 602, y: 0, width: 282, height: 32),
                  ownerPID: Int(ProcessInfo.processInfo.processIdentifier))
        ], titles: [CGRect(x: 530, y: 0, width: 42, height: 37)])
        #expect(geometry.space.leading == 85)
        #expect(geometry.space.trailing == 15)
        #expect(geometry.barHeight == 37)
        #expect(geometry.compactSpace == geometry.space)
    }

    @Test func wrappedTitlesBlockTheRightSideEvenWhenTheFirstStatusItemIsFarAway() {
        let geometry = measure([
            .init(level: status, frame: CGRect(x: 1139, y: 0, width: 76, height: 37))
        ], titles: [CGRect(x: 590, y: 1, width: 70, height: 30), CGRect(x: 848, y: 1, width: 65, height: 30)])
        #expect(geometry.space.leading == 0 && geometry.space.trailing == 0)
        #expect(geometry.compactSpace == geometry.space)
    }

    @Test func unobservableMenuOrMissingStatusMetadataDoesNotImplyFreeSpace() {
        let backdrop = MenuBarOccupancy.Window(level: menu, frame: CGRect(x: 0, y: 0, width: 1512, height: 37), isWindowServer: true)
        let missingMenu = measure([backdrop], titles: nil)
        #expect(missingMenu.space.leading == 0 && missingMenu.space.trailing == 0)
        #expect(missingMenu.barHeight == 37)
        #expect(missingMenu.compactSpace == CompactWingSpace(leading: 96, trailing: 96))
        let missingStatus = measure([backdrop], titles: [CGRect(x: 500, y: 0, width: 52, height: 37)])
        #expect(missingStatus.space.leading == 105 && missingStatus.space.trailing == 0)
    }

    @Test func hardHiddenPresentationRequiresTheMenuBackdropToBeGone() {
        let noEvidence = measure([], titles: nil)
        #expect(noEvidence.space.leading == 0 && noEvidence.space.trailing == 0)
        #expect(noEvidence.compactSpace == CompactWingSpace(leading: 96, trailing: 96))
        let native = MenuBarOccupancy.Window(level: menu, frame: CGRect(x: 0, y: 0, width: 1512, height: 37), isWindowServer: true)
        let transitioning = measure([native], titles: nil, menuBarUnavailable: true)
        #expect(transitioning.space.leading == 0 && transitioning.space.trailing == 0)
        let hidden = measure([], titles: nil, menuBarUnavailable: true)
        #expect(hidden.space.leading == 663 && hidden.space.trailing == 664)
        #expect(hidden.compactSpace == hidden.space)
    }

    @Test func hardHiddenMenusStillRespectAppOverlaysAndTheNativeStatusItem() {
        let ownPID = Int(ProcessInfo.processInfo.processIdentifier)
        let windows: [MenuBarOccupancy.Window] = [
            .init(level: status + 1, frame: CGRect(x: 600, y: 0, width: 300, height: 32), ownerPID: ownPID),
            .init(level: status, frame: CGRect(x: 869, y: 0, width: 32, height: 37), ownerPID: ownPID),
            .init(level: status + 4, frame: CGRect(x: 520, y: 3, width: 56, height: 80))
        ]
        let hidden = measure(windows, titles: nil, menuBarUnavailable: true)
        #expect(hidden.space.leading == 81 && hidden.space.trailing == 15)
        let blocked = measure(windows + [.init(level: status + 1, frame: CGRect(x: 590, y: 0, width: 310, height: 48))],
                              titles: nil, menuBarUnavailable: true)
        #expect(blocked.space.leading == 0 && blocked.space.trailing == 0)
        #expect(blocked.compactSpace == blocked.space)
    }

    @Test func noAccessibilityUsesTheActualSlackHitTargetAndIgnoresChromeRowBacking() {
        let row = CGRect(x: 0, y: 0, width: 1512, height: 37)
        let chrome = MenuBarOccupancy.Window(level: status + 1, frame: row)
        let native = MenuBarOccupancy.Window(level: menu, frame: row, isWindowServer: true)
        let slack = MenuBarOccupancy.Window(level: status, frame: CGRect(x: 869, y: 0, width: 32, height: 37))
        let cursor = MenuBarOccupancy.Window(level: Int(CGWindowLevelForKey(.cursorWindow)),
                                             frame: CGRect(x: 655, y: 3, width: 11, height: 18))
        for windows in [[chrome], [chrome, native]] {
            let open = measure(windows, titles: nil)
            #expect(open.compactSpace == CompactWingSpace(leading: 96, trailing: 96))
            #expect(open.menuSpace == .init(leading: 96, trailing: 96))
            let crowded = measure(windows + [slack, cursor], titles: nil)
            #expect(crowded.compactSpace == CompactWingSpace(leading: 96, trailing: 15))
            #expect(crowded.menuSpace == .init(leading: 96, trailing: 15))
            #expect(crowded.space == CompactWingSpace(leading: 0, trailing: 0))
        }
    }

    @Test func lowerMenuControlsRetainClicksIndependentlyOfTheCompactRow() {
        let backdrop = MenuBarOccupancy.Window(level: menu, frame: CGRect(x: 0, y: 0, width: 1512, height: 38),
                                              isWindowServer: true)
        let lowerControl = MenuBarOccupancy.Window(level: status + 1, frame: CGRect(x: 870, y: 33, width: 40, height: 5))
        let result = measure([backdrop, lowerControl], titles: nil)
        #expect(result.compactSpace == .init(leading: 96, trailing: 96))
        #expect(result.menuSpace == .init(leading: 96, trailing: 16))
        #expect(result.space == .init(leading: 0, trailing: 0))
    }

    @Test func compactWindowsLimitOnlyTheSideTheyActuallyTouch() {
        let nearLeft = MenuBarOccupancy.Window(level: status + 1, frame: CGRect(x: 568, y: 0, width: 60, height: 31))
        let outsideRow = MenuBarOccupancy.Window(level: status + 2, frame: CGRect(x: 640, y: 38, width: 280, height: 90))
        let ownPanel = MenuBarOccupancy.Window(level: status + 1, frame: CGRect(x: 625, y: 0, width: 260, height: 32),
                                              ownerPID: Int(ProcessInfo.processInfo.processIdentifier))
        let ownStatus = MenuBarOccupancy.Window(level: status, frame: CGRect(x: 855, y: 0, width: 31, height: 37),
                                               ownerPID: Int(ProcessInfo.processInfo.processIdentifier))
        let result = measure([nearLeft, outsideRow, ownPanel, ownStatus], titles: nil)
        #expect(result.compactSpace == CompactWingSpace(leading: 29, trailing: 1))
        let known = measure([nearLeft, outsideRow, ownPanel, ownStatus],
                            titles: [CGRect(x: 200, y: 0, width: 40, height: 35)])
        #expect(known.space == result.compactSpace)
        #expect(known.space == known.compactSpace)
    }

    @Test func anOffsetDisplayIgnoresNeighboringMenuBarsWindowsBelowTheRowAndFullWidthSurfaces() {
        let screen = CGRect(x: -100, y: -982, width: 1512, height: 982)
        let camera = CGRect(x: 563, y: -982, width: 185, height: 32)
        let geometry = measure([
            .init(level: status, frame: CGRect(x: 748, y: 0, width: 35, height: 37)),
            .init(level: status, frame: CGRect(x: -100, y: -982, width: 1512, height: 37)),
            .init(level: status, frame: CGRect(x: 750, y: -945, width: 35, height: 400)),
            .init(level: status, frame: CGRect(x: 795, y: -982, width: 35, height: 37))
        ], titles: [CGRect(x: 500, y: -982, width: 30, height: 37), CGRect(x: 563, y: 0, width: 40, height: 37)],
           display: screen, camera: camera)
        #expect(geometry.space.leading == 27 && geometry.space.trailing == 41)
        #expect(geometry.barHeight == 37)
    }
}
