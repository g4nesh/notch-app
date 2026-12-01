import ApplicationServices
import Foundation
import Testing
@testable import Turnbell

struct MenuBarOccupancyTests {
    private let menu = Int(CGWindowLevelForKey(.mainMenuWindow))
    private let status = Int(CGWindowLevelForKey(.statusWindow))

    private func measure(_ windows: [MenuBarOccupancy.Window], titles: [CGRect]?,
                         display: CGRect = CGRect(x: 0, y: 0, width: 1512, height: 982),
                         camera: CGRect = CGRect(x: 663, y: 0, width: 185, height: 32)) -> MenuBarOccupancy.Measurement {
        MenuBarOccupancy(displayBounds: display, cameraBounds: camera, minimumHeight: 32, menuOwnerPID: nil)
            .measure(windows: windows, menuItems: titles)
    }

    @Test func slackLeavesFifteenPointsAfterTheGutter() {
        let geometry = measure([
            .init(level: menu, frame: CGRect(x: 0, y: 0, width: 1512, height: 37), isWindowServer: true),
            .init(level: status, frame: CGRect(x: 869, y: 0, width: 32, height: 37)),
            .init(level: status + 1, frame: CGRect(x: 602, y: 0, width: 282, height: 32))
        ], titles: [CGRect(x: 530, y: 0, width: 42, height: 37)])
        #expect(geometry.space.leading == 85)
        #expect(geometry.space.trailing == 15)
        #expect(geometry.barHeight == 37)
        #expect(geometry.canTuckUnderCamera)
    }

    @Test func wrappedTitlesBlockTheRightSideEvenWhenTheFirstStatusItemIsFarAway() {
        let geometry = measure([
            .init(level: status, frame: CGRect(x: 1139, y: 0, width: 76, height: 37))
        ], titles: [CGRect(x: 590, y: 1, width: 70, height: 30), CGRect(x: 848, y: 1, width: 65, height: 30)])
        #expect(geometry.space.leading == 0 && geometry.space.trailing == 0)
    }

    @Test func unobservableMenuOrMissingStatusMetadataDoesNotImplyFreeSpace() {
        let backdrop = MenuBarOccupancy.Window(level: menu, frame: CGRect(x: 0, y: 0, width: 1512, height: 37), isWindowServer: true)
        let missingMenu = measure([backdrop], titles: nil)
        #expect(missingMenu.space.leading == 0 && missingMenu.space.trailing == 0)
        #expect(missingMenu.barHeight == 37)
        #expect(missingMenu.canTuckUnderCamera)
        let missingStatus = measure([backdrop], titles: [CGRect(x: 500, y: 0, width: 52, height: 37)])
        #expect(missingStatus.space.leading == 105 && missingStatus.space.trailing == 0)
    }

    @Test func tuckRequiresNativeBarAndChecksTheExposedStripBelowTheCamera() {
        let row = CGRect(x: 0, y: 0, width: 1512, height: 37)
        let native = MenuBarOccupancy.Window(level: menu, frame: row, isWindowServer: true)
        #expect(!measure([], titles: nil).canTuckUnderCamera)
        #expect(!measure([.init(level: menu, frame: row)], titles: nil).canTuckUnderCamera)
        #expect(!measure([native, .init(level: status, frame: CGRect(x: 846, y: 1, width: 20, height: 35))],
                         titles: nil).canTuckUnderCamera)
        #expect(!measure([native, .init(level: status + 4, frame: CGRect(x: 590, y: 33, width: 890, height: 90))],
                         titles: nil).canTuckUnderCamera)
        #expect(!measure([native], titles: [CGRect(x: 648, y: 1, width: 35, height: 35)]).canTuckUnderCamera)
        #expect(measure([native, .init(level: status, frame: CGRect(x: 848, y: 1, width: 20, height: 35))],
                        titles: [CGRect(x: 660, y: 0, width: 35, height: 32)]).canTuckUnderCamera)
    }

    @Test func tuckedPanelDoesNotBlockItselfAndOwnStatusItemStillCounts() {
        let native = MenuBarOccupancy.Window(level: menu, frame: CGRect(x: 0, y: 0, width: 1512, height: 37), isWindowServer: true)
        let belowCamera = CGRect(x: 715, y: 32, width: 80, height: 28)
        let ownPID = Int(ProcessInfo.processInfo.processIdentifier)
        #expect(measure([native, .init(level: status + 1, frame: belowCamera, ownerPID: ownPID)], titles: nil).canTuckUnderCamera)
        #expect(!measure([native, .init(level: status, frame: belowCamera, ownerPID: ownPID)], titles: nil).canTuckUnderCamera)
        #expect(!measure([native, .init(level: status + 1, frame: belowCamera, ownerPID: -1)], titles: nil).canTuckUnderCamera)
    }

    @Test func anOffsetDisplayIgnoresNeighboringMenuBarsTallWindowsAndFullWidthSurfaces() {
        let screen = CGRect(x: -100, y: -982, width: 1512, height: 982)
        let camera = CGRect(x: 563, y: -982, width: 185, height: 32)
        let geometry = measure([
            .init(level: status, frame: CGRect(x: 748, y: 0, width: 35, height: 37)),
            .init(level: status, frame: CGRect(x: -100, y: -982, width: 1512, height: 37)),
            .init(level: status, frame: CGRect(x: 750, y: -982, width: 35, height: 400)),
            .init(level: status, frame: CGRect(x: 795, y: -982, width: 35, height: 37))
        ], titles: [CGRect(x: 500, y: -982, width: 30, height: 37), CGRect(x: 563, y: 0, width: 40, height: 37)],
           display: screen, camera: camera)
        #expect(geometry.space.leading == 27 && geometry.space.trailing == 41)
        #expect(geometry.barHeight == 37)
    }
}
