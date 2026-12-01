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
                        #expect(layout.attached && layout.frame.maxY == screen.frame.maxY && layout.cameraWidth == camera.width)
                        #expect(layout.frame.minX >= camera.minX - left && layout.frame.maxX <= camera.maxX + right)
                        if layout.compactRowTop > 0 {
                            #expect(layout.compactRowTop >= 36 && identities.contains(.bars) == playing)
                            #expect(abs(layout.frame.midX - camera.midX) <= 0.5)
                        }
                        for mark in marks {
                            let x = layout.frame.minX + mark.start
                            let point = CGPoint(x: x + mark.size / 2,
                                                y: layout.frame.maxY - layout.compactRowTop - layout.compactRowHeight / 2)
                            #expect(mark.hit.lowerBound <= mark.start && mark.start + mark.size <= mark.hit.upperBound)
                            #expect(layout.isSoundPoint(point, in: layout.frame) == mark.indicator.opensSound)
                            if layout.compactRowTop == 0 { #expect(x + mark.size <= camera.minX || x >= camera.maxX) }
                            else { #expect(!layout.isSoundPoint(CGPoint(x: point.x, y: camera.midY), in: layout.frame)) }
                        }
                    }
                }
            }
        }
    }

    @Test func crowdedHeadersMoveTheirControlsBelowTheMenuWhileTheBodyStaysAnchored() throws {
        let screen = Screen()
        let camera = try #require(screen.cameraHousing)
        let example = CompletionEvent.preview(.codex)
        let notice = AppNotice(appName: "Messages", title: "Preview", body: "", receivedAt: .now, bundleIdentifier: nil)
        let contents: [NotchContent] = [.activity, .conversation(example), .completion(example), .appReminder(.notice(notice))]
        for content in contents {
            let normal = NotchLayout(screen: screen, content: content, page: .activity, active: 0, recent: 0)
            #expect(normal.frame.maxY == screen.frame.maxY && normal.headerHeight == camera.height)
            #expect(normal.headerCameraWidth == camera.width && normal.headerTopInset == 0)
            for space in [CompactWingSpace(leading: 300, trailing: 15), .init(leading: 10, trailing: 300)] {
                let layout = NotchLayout(screen: screen, content: content, page: .activity, active: 0, recent: 0,
                                         wingSpace: space, menuBarHeight: 40)
                #expect(layout.attached && layout.cameraWidth == camera.width)
                #expect(layout.frame.maxY == normal.frame.maxY && layout.frame.width == normal.frame.width)
                #expect(layout.frame.midX == normal.frame.midX)
                #expect(layout.headerTopInset == 40 && layout.headerCameraWidth == 0)
                #expect(layout.frame.height - layout.headerHeight == normal.frame.height - normal.headerHeight)
            }
        }
        let slackBeyondLabels = NotchLayout(screen: screen, content: .activity, page: .activity, active: 0, recent: 0,
                                             wingSpace: .init(leading: 109, trailing: 94), menuBarHeight: 38)
        #expect(slackBeyondLabels.headerTopInset == 0 && slackBeyondLabels.headerCameraWidth == camera.width)
        #expect(slackBeyondLabels.headerHeight == 38) // The following toolbar clears the bottom of the menu.
        let quiet = NotchLayout(screen: screen, content: .idle, page: .activity, active: 0, recent: 0,
                                wingSpace: .init(leading: 0, trailing: 0), menuBarHeight: 40)
        #expect(quiet.frame == camera)
    }

    @Test func closedWingsExtendTheCameraOnlyEnoughForACompleteIndicatorRow() throws {
        let screen = Screen()
        let camera = try #require(screen.cameraHousing)
        let row = NotchLayout(screen: screen, content: .idle, page: .activity, active: 2, recent: 0,
                              hasPlayback: true, activeProviders: 2, wingSpace: .init(leading: 0, trailing: 15),
                              menuBarHeight: 40)
        #expect(row.frame.maxY == camera.maxY && row.frame.minX == camera.minX && row.frame.maxX == camera.maxX)
        #expect(row.compactRowTop == 40 && row.compactRowHeight == 19)
        #expect(row.compactTabWidth == 72)
        #expect(row.frame.height == row.compactRowTop + row.compactRowHeight)
        #expect(Set(row.compact.placements.map(\.indicator)) == [.agent(0), .agent(1), .player, .bars])
        #expect(row.compact.placements.map(\.size) == [13, 13, 15, 10])
        let bounds = CGRect(origin: .zero, size: row.frame.size)
        let path = NotchOutline(attached: true, expanded: false).path(in: bounds).cgPath
        for glyph in row.compact.placements {
            for x in [glyph.start, glyph.start + glyph.size] {
                for y in [-glyph.size / 2, glyph.size / 2] {
                    #expect(path.contains(CGPoint(x: x, y: row.compactRowTop + row.compactRowHeight / 2 + y)))
                }
            }
        }
    }

    @Test func anonymousPlaybackUsesASingleWaveAndTheOriginalMotionReference() throws {
        let screen = Screen()
        let camera = try #require(screen.cameraHousing)
        func layout(_ space: CompactWingSpace, identified: Bool, agents: Int = 0) -> NotchLayout {
            NotchLayout(screen: screen, content: .idle, page: .sound, active: agents, recent: 0,
                        hasPlayback: true, hasPlayerMark: identified, activeProviders: agents,
                        wingSpace: space, menuBarHeight: 40)
        }
        let blocked = CompactWingSpace(leading: 0, trailing: 0)
        let normal = layout(.unrestricted, identified: true)
        let inline = layout(.unrestricted, identified: false)
        #expect(inline.compactTabWidth == nil && inline.frame.height == camera.height)
        #expect(inline.compact.placements.map(\.indicator) == [.bars])
        #expect(inline.frame.width < normal.frame.width && inline.uncrowdedSize == normal.frame.size)
        let tab = layout(blocked, identified: false)
        let bar = try #require(tab.compact.placements.first)
        #expect(tab.compact.placements.count == 1 && bar.indicator == .bars && bar.size == 10)
        #expect(tab.compactTabWidth == 32 && tab.compactRowHeight == 12 && tab.frame.width == camera.width)
        #expect(tab.uncrowdedSize == normal.frame.size)
        let y = tab.frame.minY + tab.compactRowHeight / 2
        #expect(tab.isSoundPoint(CGPoint(x: camera.midX, y: y), in: tab.frame))
        #expect(!tab.isSoundPoint(CGPoint(x: camera.midX + 17, y: y), in: tab.frame))
        #expect(!tab.isSoundPoint(CGPoint(x: camera.midX, y: camera.midY), in: tab.frame))
        let identified = layout(blocked, identified: true)
        #expect(identified.compactTabWidth == 40 && identified.compactRowHeight == 19)
        #expect(identified.compact.placements.map(\.indicator) == [.player, .bars])
        // Enough space for only the agent or the waveform. The tab keeps both visible.
        let mixed = layout(.init(leading: 38, trailing: 0), identified: false, agents: 1)
        #expect(mixed.compact.placements.map(\.indicator) == [.agent(0), .bars])
        #expect(mixed.compactTabWidth == 38 && mixed.compactRowHeight == 18)

        var external = screen
        external.cameraHousing = nil
        let externalGeneric = NotchLayout(screen: external, content: .idle, page: .sound, active: 0, recent: 0,
                                          hasPlayback: true, hasPlayerMark: false)
        let externalPrevious = NotchLayout(screen: external, content: .idle, page: .sound, active: 0, recent: 0,
                                           hasPlayback: true, hasPlayerMark: true)
        #expect(externalGeneric.compactTabWidth == nil && externalGeneric.compact.placements.map(\.indicator) == [.bars])
        #expect(externalGeneric.uncrowdedSize == externalPrevious.frame.size)
    }

    @Test func onlyAConfirmedClearCameraUndersideRaisesTheCompactWaveform() throws {
        let screen = Screen()
        let camera = try #require(screen.cameraHousing)
        let space = CompactWingSpace(leading: 0, trailing: 0)
        func layout(_ content: NotchContent, clear: Bool, display: Screen? = nil) -> NotchLayout {
            NotchLayout(screen: display ?? screen, content: content, page: .sound, active: 0, recent: 0,
                        hasPlayback: true, hasPlayerMark: false, wingSpace: space,
                        menuBarHeight: 38, canUseCameraUnderside: clear)
        }
        let safe = layout(.idle, clear: true)
        let blocked = layout(.idle, clear: false)
        let unknown = NotchLayout(screen: screen, content: .idle, page: .sound, active: 0, recent: 0,
                                  hasPlayback: true, hasPlayerMark: false, wingSpace: space, menuBarHeight: 38)
        #expect(safe.compactRowTop == camera.height && safe.frame.minY == camera.minY - 12)
        #expect(blocked.compactRowTop == 38 && unknown.frame == blocked.frame)
        #expect(safe.compactTabWidth == blocked.compactTabWidth && safe.uncrowdedSize == blocked.uncrowdedSize)
        #expect(safe.frame.maxY == blocked.frame.maxY)
        #expect(layout(.activity, clear: true).frame == layout(.activity, clear: false).frame)
        let nearUnderside = CGPoint(x: camera.midX, y: camera.minY - 1)
        #expect(safe.isSoundPoint(nearUnderside, in: safe.frame))
        #expect(!blocked.isSoundPoint(nearUnderside, in: blocked.frame))

        var narrow = screen
        narrow.cameraHousing = CGRect(x: camera.midX - 15, y: camera.minY, width: 30, height: camera.height)
        #expect(layout(.idle, clear: true, display: narrow).compactRowTop == 38)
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
                #expect(!layout.attached && visible.contains(layout.frame))
                #expect(layout.frame.maxY <= screenFrame.maxY - 30)
            }
        }
    }
}
