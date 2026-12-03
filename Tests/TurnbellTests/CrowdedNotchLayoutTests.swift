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

    @Test func slackBesideCameraKeepsPlayerAndAgentLeftAndFourBarsRight() throws {
        let screen = Screen()
        let camera = try #require(screen.cameraHousing)
        let slack = CGRect(x: 869, y: 946, width: 32, height: 36)
        let space = CompactWingSpace(leading: 100, trailing: slack.minX - camera.maxX - 6)
        let layout = NotchLayout(screen: screen, content: .idle, page: .activity, active: 1, recent: 0,
                                 hasPlayback: true, activeProviders: 1, wingSpace: space, menuBarHeight: 36)
        #expect(layout.frame.maxY == camera.maxY && layout.frame.height == camera.height)
        #expect(layout.frame.maxX <= slack.minX - 6 && layout.compact.trailingWidth == 15)
        #expect(layout.compact.placements.map(\.indicator) == [.agent(0), .player, .bars])
        #expect(layout.compact.placements.map(\.size) == [18, 24, 8])
        for mark in layout.compact.placements {
            let start = layout.frame.minX + mark.start
            if mark.indicator == .bars { #expect(start >= camera.maxX) }
            else { #expect(start + mark.size <= camera.minX) }
            #expect(layout.isSoundPoint(.init(x: start + mark.size / 2, y: camera.midY), in: layout.frame)
                    == mark.indicator.opensSound)
        }
    }

    @Test func compactWingsStayInTheMenuRowAcrossBothSidesAndEveryContentCombination() throws {
        let screen = Screen()
        let camera = try #require(screen.cameraHousing)
        for left: CGFloat in [0, 12, 15, 23, 30, 45, 70, 100] {
            for right: CGFloat in [0, 12, 15, 23, 30, 45, 70, 100] {
                for count in 0...2 {
                    for playing in [false, true] where playing || count > 0 {
                        let layout = NotchLayout(screen: screen, content: .idle, page: .activity,
                                                 active: count, recent: 0, hasPlayback: playing, activeProviders: count,
                                                 wingSpace: .init(leading: left, trailing: right), menuBarHeight: 38)
                        let marks = layout.compact.placements
                        #expect(layout.attached && layout.frame.height == camera.height && layout.frame.maxY == camera.maxY)
                        #expect(layout.frame.minX >= camera.minX - left && layout.frame.maxX <= camera.maxX + right)
                        #expect(Set(marks.map(\.indicator)).count == marks.count)
                        if left < 15 && right < 15 { #expect(layout.frame == camera && marks.isEmpty) }
                        if left >= 100 && right >= 15 {
                            #expect(marks.count == count + (playing ? 2 : 0))
                            #expect(marks.filter { $0.indicator != .bars }.allSatisfy { $0.start + $0.size <= layout.compact.leadingWidth })
                        }
                        for mark in marks {
                            let x = layout.frame.minX + mark.start
                            #expect(x + mark.size <= camera.minX || x >= camera.maxX)
                            #expect(mark.hit.lowerBound <= mark.start && mark.start + mark.size <= mark.hit.upperBound)
                            let point = CGPoint(x: x + mark.size / 2, y: camera.midY)
                            #expect(layout.isSoundPoint(point, in: layout.frame) == mark.indicator.opensSound)
                            #expect(!layout.isSoundPoint(.init(x: point.x, y: camera.minY - 2), in: layout.frame))
                        }
                    }
                }
            }
        }
    }

    @Test func activityStaysInlineAndOtherControlsClearTheMenuWhileTheBodyStaysAnchored() throws {
        let screen = Screen()
        let camera = try #require(screen.cameraHousing)
        let example = CompletionEvent.preview(.codex)
        let notice = AppNotice(appName: "Messages", title: "Preview", body: "", receivedAt: .now, bundleIdentifier: nil)
        let contents: [NotchContent] = [.activity, .conversation(example), .completion(example), .appReminder(.notice(notice))]
        for content in contents {
            let normal = NotchLayout(screen: screen, content: content, page: .activity, active: 0, recent: 0)
            #expect(normal.frame.maxY == screen.frame.maxY)
            if case .activity = content {
                #expect(normal.headerHeight == 36)
            } else {
                #expect(normal.headerHeight == camera.height)
            }
            #expect(normal.headerCameraWidth == camera.width && normal.headerTopInset == 0)
            for space in [CompactWingSpace(leading: 300, trailing: 15), .init(leading: 10, trailing: 300)] {
                let layout = NotchLayout(screen: screen, content: content, page: .activity, active: 0, recent: 0,
                                         wingSpace: space, menuBarHeight: 40)
                #expect(layout.attached && layout.cameraWidth == camera.width)
                #expect(layout.frame.maxY == normal.frame.maxY && layout.frame.width == normal.frame.width)
                #expect(layout.frame.midX == normal.frame.midX)
                if case .activity = content {
                    #expect(layout.headerTopInset == 0 && layout.headerCameraWidth == camera.width)
                    #expect(layout.headerHeight == 40)
                } else {
                    #expect(layout.headerTopInset == 43 && layout.headerCameraWidth == 0)
                }
                #expect(layout.uncrowdedSize == normal.uncrowdedSize)
                if case .completion = content {
                    #expect(layout.frame.height - layout.headerHeight == NotchLayout.completionBottom)
                } else {
                    #expect(layout.frame.height - layout.headerHeight == normal.frame.height - normal.headerHeight)
                }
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

    @Test func blockedWingsRestoreTheBareCameraAndKeepHistoricalMotionTiming() throws {
        let screen = Screen()
        let camera = try #require(screen.cameraHousing)
        func idle(_ space: CompactWingSpace, identified: Bool, agents: Int = 0) -> NotchLayout {
            NotchLayout(screen: screen, content: .idle, page: .sound, active: agents, recent: 0,
                        hasPlayback: true, hasPlayerMark: identified, activeProviders: agents,
                        wingSpace: space, menuBarHeight: 38)
        }
        let normal = idle(.unrestricted, identified: true)
        let blocked = CompactWingSpace(leading: 0, trailing: 0)
        for identified in [false, true] {
            let quiet = idle(blocked, identified: identified)
            #expect(quiet.frame == camera && quiet.compact.placements.isEmpty)
            #expect(quiet.uncrowdedSize == normal.frame.size)
        }
        let inline = idle(.unrestricted, identified: false)
        #expect(inline.compact.placements.map(\.indicator) == [.bars])
        #expect(inline.compact.placements[0].start >= camera.width)
        #expect(inline.frame.width < normal.frame.width && inline.uncrowdedSize == normal.frame.size)

        let twoTurns = idle(.init(leading: 100, trailing: 0), identified: true, agents: 2)
        #expect(twoTurns.compact.placements.map(\.indicator) == [.agent(0), .agent(1), .player])
        // A single left badge and the narrow right meter can still represent both kinds of activity.
        let limited = idle(.init(leading: 30, trailing: 15), identified: true, agents: 2)
        #expect(limited.compact.placements.map(\.indicator) == [.agent(0), .bars])
        #expect(limited.compact.trailingWidth == 15)

        var external = screen
        external.cameraHousing = nil
        let externalGeneric = NotchLayout(screen: external, content: .idle, page: .sound, active: 0, recent: 0,
                                          hasPlayback: true, hasPlayerMark: false)
        let externalPrevious = NotchLayout(screen: external, content: .idle, page: .sound, active: 0, recent: 0,
                                           hasPlayback: true, hasPlayerMark: true)
        #expect(externalGeneric.compact.placements.map(\.indicator) == [.bars])
        #expect(externalGeneric.uncrowdedSize == externalPrevious.frame.size)
    }

    @Test func crowdedResultFitsTheHeadlineAndOnlyTheExcerptItDisplays() {
        let screen = Screen()
        func result(_ summary: String?) -> NotchLayout {
            var event = CompletionEvent.preview(.codex)
            event.summary = summary
            return NotchLayout(screen: screen, content: .completion(event), page: .activity, active: 0, recent: 0,
                               wingSpace: .init(leading: 0, trailing: 15), menuBarHeight: 38)
        }
        let empty = result(nil), short = result("Build passed.")
        let long = result(String(repeating: "A long line of readable output. ", count: 12))
        #expect(result("   \n  ").frame == empty.frame)
        #expect(empty.headerRowHeight == 24)
        let markTop = empty.headerTopInset + (empty.headerRowHeight - 18) / 2
        #expect(markTop == 44)
        #expect(short.frame.height - empty.frame.height == NotchLayout.completionExcerptGap + NotchLayout.completionLineHeight)
        #expect(long.frame.height - short.frame.height == NotchLayout.completionLineHeight)
        // A wrapped excerpt still fits inside the previous 24pt header plus 62pt body.
        #expect(long.frame.height - 38 <= 86)
        #expect(long.uncrowdedSize == short.uncrowdedSize)
    }

    @Test func movingStatusItemsCannotStretchTheOpenNotch() {
        let screen = Screen()
        for content in [NotchContent.completion(.preview(.codex)), .activity] {
            func result(room: CGFloat) -> NotchLayout {
                NotchLayout(screen: screen, content: content, page: .activity, active: 1, recent: 0,
                            activeProviders: 1, wingSpace: .init(leading: 96, trailing: room), menuBarHeight: 38,
                            headerWingSpace: .init(leading: 0, trailing: 0))
            }
            let tight = result(room: 0), medium = result(room: 31), wide = result(room: 96)
            #expect(tight.frame == medium.frame && medium.frame == wide.frame)
            if case .activity = content {
                #expect(tight.headerTopInset == 0 && tight.headerCameraWidth == tight.cameraWidth)
            } else {
                #expect(tight.headerTopInset == 41 && tight.headerCameraWidth == 0)
            }
            #expect(wide.uncrowdedSize == tight.uncrowdedSize)
        }
    }

    @Test func passiveStatusRowAndActiveControlsUseSeparateClearance() {
        let screen = Screen()
        let measured = CompactWingSpace(leading: 100, trailing: 100)
        let verified = CompactWingSpace(leading: 0, trailing: 100)
        func layout(_ content: NotchContent) -> NotchLayout {
            NotchLayout(screen: screen, content: content, page: .activity, active: 1, recent: 0,
                        hasPlayback: true, activeProviders: 1, wingSpace: measured, menuBarHeight: 38,
                        headerWingSpace: verified)
        }
        let compact = layout(.idle)
        #expect(compact.compact.placements.map(\.indicator) == [.agent(0), .player, .bars])
        #expect(compact.frame.height == 32)
        #expect(layout(.activity).headerTopInset == 0)
        #expect(layout(.activity).headerHeight == 38)
        #expect(layout(.conversation(.preview(.codex))).headerTopInset == 41)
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
