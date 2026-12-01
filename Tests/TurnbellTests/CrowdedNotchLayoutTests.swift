import AppKit
import Testing
@testable import Turnbell

@MainActor
struct CrowdedNotchLayoutTests {
    private struct Screen: NotchDisplayGeometry {
        var frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        var visibleFrame = CGRect(x: 0, y: 72, width: 1512, height: 874)
        var cameraHousing: CGRect? = CGRect(x: 663, y: 950, width: 185, height: 32)
    }

    @Test func slackBesideCameraMovesPlaybackToTheOpenWing() throws {
        let screen = Screen()
        let camera = try #require(screen.cameraHousing)
        let slack = CGRect(x: 869, y: 946, width: 32, height: 36)
        let space = CompactWingSpace(leading: 100, trailing: slack.minX - camera.maxX - 6)
        let layout = NotchLayout(screen: screen, content: .idle, page: .activity, active: 1, recent: 0,
                                 hasPlayback: true, activeProviders: 1, wingSpace: space, menuBarHeight: 36)
        #expect(layout.attached)
        #expect(layout.frame.maxY == screen.frame.maxY)
        #expect(layout.frame.maxX <= slack.minX - 6)
        #expect(layout.compact.trailingWidth == 0)
        #expect(layout.compact.placements.map(\.indicator) == [.agent(0), .player, .bars])
        for mark in layout.compact.placements {
            #expect(layout.frame.minX + mark.start + mark.size <= camera.minX)
            let center = layout.frame.minX + mark.start + mark.size / 2
            #expect(layout.compact.isSoundWing(center, in: layout.frame) == mark.indicator.opensSound)
        }
    }

    @Test func constrainedWingsKeepProviderAndPlayerIdentitiesAndClickTargets() throws {
        let screen = Screen()
        let camera = try #require(screen.cameraHousing)
        for left: CGFloat in [0, 15, 30, 45, 70, 100] {
            for right: CGFloat in [0, 15, 30, 45, 70, 100] {
                for count in 0...2 {
                    for playing in [false, true] where playing || count > 0 {
                        let layout = NotchLayout(screen: screen, content: .idle, page: .activity,
                                                 active: count, recent: 0, hasPlayback: playing, activeProviders: count,
                                                 wingSpace: .init(leading: left, trailing: right), menuBarHeight: 36)
                        let marks = layout.compact.placements
                        let identities = Set(marks.map(\.indicator))
                        for i in 0..<count { #expect(identities.contains(.agent(i))) }
                        #expect(identities.contains(.player) == playing)
                        if layout.attached {
                            #expect(layout.frame.minX >= camera.minX - left)
                            #expect(layout.frame.maxX <= camera.maxX + right)
                        } else {
                            #expect(layout.frame.maxY <= 946 && layout.cameraWidth == 0)
                            #expect(abs(layout.frame.midX - camera.midX) <= 0.5)
                            #expect(identities.contains(.bars) == playing)
                        }
                        for mark in marks {
                            let x = layout.frame.minX + mark.start
                            #expect(mark.hit.lowerBound <= mark.start && mark.start + mark.size <= mark.hit.upperBound)
                            #expect(layout.compact.isSoundWing(x + mark.size / 2, in: layout.frame) == mark.indicator.opensSound)
                            if layout.attached { #expect(x + mark.size <= camera.minX || x >= camera.maxX) }
                        }
                    }
                }
            }
        }
    }

    @Test func crowdedExpandedSurfacesAndRemindersOpenBelowTheCompleteMenuBand() throws {
        let screen = Screen()
        let example = CompletionEvent.preview(.codex)
        let notice = AppNotice(appName: "Messages", title: "Preview", body: "", receivedAt: .now, bundleIdentifier: nil)
        let contents: [NotchContent] = [.activity, .conversation(example), .completion(example), .appReminder(.notice(notice))]
        for content in contents {
            let layout = NotchLayout(screen: screen, content: content, page: .activity, active: 0, recent: 0,
                                     wingSpace: .init(leading: 0, trailing: 15), menuBarHeight: 40, canTuckUnderCamera: true)
            #expect(layout.belowMenuBar && !layout.attached && layout.cameraWidth == 0)
            #expect(!layout.tuckedUnderCamera)
            #expect(layout.frame.maxY <= screen.frame.maxY - 40)
            #expect(screen.visibleFrame.contains(layout.frame))
        }
        let hidden = NotchLayout(screen: screen, content: .idle, page: .activity, active: 0, recent: 0,
                                 wingSpace: .init(leading: 0, trailing: 0), menuBarHeight: 40)
        #expect(hidden.frame == screen.cameraHousing)
    }

    @Test func compactTabTouchesTheCameraOnlyInAClearCorridor() throws {
        let screen = Screen()
        let camera = try #require(screen.cameraHousing)
        let space = CompactWingSpace(leading: 0, trailing: 15)
        let tab = NotchLayout(screen: screen, content: .idle, page: .activity, active: 2, recent: 0,
                              hasPlayback: true, activeProviders: 2, wingSpace: space, menuBarHeight: 40,
                              canTuckUnderCamera: true)
        #expect(tab.tuckedUnderCamera && tab.cameraWidth == 0)
        #expect(tab.frame.height == 24 && tab.frame.maxY == camera.minY)
        #expect(tab.frame.minX >= camera.minX && tab.frame.maxX <= camera.maxX)
        #expect(Set(tab.compact.placements.map(\.indicator)) == [.agent(0), .agent(1), .player, .bars])
        let bounds = CGRect(origin: .zero, size: tab.frame.size)
        let path = NotchOutline(attached: false, expanded: false, tucked: true).path(in: bounds).cgPath
        #expect(path.contains(CGPoint(x: 0.5, y: 0.5)))
        #expect(!path.contains(CGPoint(x: 0.5, y: bounds.height - 0.5)))
        for glyph in tab.compact.placements {
            for x in [glyph.start, glyph.start + glyph.size] {
                for y in [bounds.midY - glyph.size / 2, bounds.midY + glyph.size / 2] {
                    #expect(path.contains(CGPoint(x: x, y: y)))
                }
            }
        }
        let blocked = NotchLayout(screen: screen, content: .idle, page: .activity, active: 2, recent: 0,
                                  hasPlayback: true, activeProviders: 2, wingSpace: space, menuBarHeight: 40)
        #expect(!blocked.tuckedUnderCamera && blocked.frame.maxY <= screen.frame.maxY - 40)
        var narrow = screen
        narrow.cameraHousing = CGRect(x: camera.midX - 15, y: camera.minY, width: 30, height: camera.height)
        let wideRow = NotchLayout(screen: narrow, content: .idle, page: .activity, active: 2, recent: 0,
                                  hasPlayback: true, activeProviders: 2, wingSpace: space, menuBarHeight: 40,
                                  canTuckUnderCamera: true)
        #expect(!wideRow.tuckedUnderCamera && wideRow.frame.maxY <= narrow.frame.maxY - 40)
    }

    @Test func externalScreenHandlesEitherDockEdgeAndAutoHiddenMenus() {
        let screenFrame = CGRect(x: -380, y: 110, width: 380, height: 860)
        for dockOnLeft in [true, false] {
            let visible = CGRect(x: screenFrame.minX + (dockOnLeft ? 58 : 0), y: screenFrame.minY,
                                 width: screenFrame.width - 58, height: screenFrame.height)
            let screen = Screen(frame: screenFrame, visibleFrame: visible, cameraHousing: nil)
            for content: NotchContent in [.idle, .activity, .conversation(.preview(.codex))] {
                let layout = NotchLayout(screen: screen, content: content, page: .activity, active: 0, recent: 0,
                                         hasPlayback: true, menuBarHeight: 30)
                #expect(layout.belowMenuBar && visible.contains(layout.frame))
                #expect(layout.frame.maxY <= screenFrame.maxY - 30)
            }
        }
    }
}
