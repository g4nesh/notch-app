import Foundation
import Testing
@testable import Turnbell

@Test func messagesSummaryKeepsPunctuationAndUsesTheInstalledSender() throws {
    let text = try #require(BannerText(summary: "Messages, Alex, Meeting at 3, bring notes.", labels: [:],
                                       stackingID: "Notification for com.apple.MobileSMS", installedName: "Messages"))
    #expect(text.title == "Alex")
    #expect(text.body == "Meeting at 3, bring notes.")
    #expect(text.bundleIdentifier == "com.apple.MobileSMS")
    let senderOnly = try #require(BannerText(summary: "Alex, New message", labels: [:],
                                             stackingID: "com.apple.MobileSMS", installedName: "Messages"))
    #expect(senderOnly.title == "Alex" && senderOnly.body == "New message")
}

@Test func structuredDotAlertUsesVisibleLabelsAndUnknownAppsCanAppear() throws {
    let text = try #require(BannerText(summary: "ChatGPT Dot, Thread ready", labels: ["title": "Thread ready", "subtitle": "Local chat", "body": "View your result"], stackingID: nil, installedName: nil))
    #expect(text.bundleIdentifier == "com.openai.codex")
    #expect(text.title == "Thread ready" && text.body == "Local chat\nView your result")
    let unknown = try #require(BannerText(summary: "Example, Notification", labels: [:], stackingID: nil, installedName: nil))
    #expect(unknown.bundleIdentifier == nil && unknown.title == "Notification" && unknown.body.isEmpty)
    #expect(BannerText(summary: "Messages", labels: [:], stackingID: nil, installedName: nil) == nil)
}

@Test func notificationPollingIgnoresInitialBannersAndDeliversEachArrivalOnce() throws {
    let text = try #require(BannerText(summary: "iMessage, New message", labels: [:], stackingID: nil, installedName: nil))
    let initial = VisibleBanner(element: 1, text: text)
    let newer = VisibleBanner(element: 2, text: text)
    var arrivals = BannerArrivals()
    #expect(arrivals.update([initial]).isEmpty)
    #expect(arrivals.update([initial, newer, newer]) == [text])
    #expect(arrivals.update([newer]).isEmpty)
    #expect(arrivals.update([]).isEmpty)
    #expect(arrivals.update([newer]) == [text])
}

@Test @MainActor func notificationMonitoringIsOffBeforeOptIn() {
    let prefs = UserDefaults(suiteName: "NotchBannerTests-\(UUID())")!
    let monitor = AppNoticeMonitor(defaults: prefs)
    monitor.start()
    #expect(!monitor.enabled && monitor.status == "Off" && monitor.latest == nil)
}

@Test func notificationNodesDistinguishBannerHostsFromSidebarAndWidgets() {
    #expect(NotificationNodeKind.classify(subrole: "AXNotificationCenterAlertStack", identifier: nil) == .content)
    #expect(NotificationNodeKind.classify(subrole: "AXNotificationCenterBannerWindow", identifier: nil) == .content)
    #expect(NotificationNodeKind.classify(subrole: "AXButton", identifier: "widget-editor-button") == .excludedWindow)
    #expect(NotificationNodeKind.classify(subrole: "AXGroup", identifier: "widget-local:Calendar") == .excludedWindow)
    #expect(NotificationNodeKind.classify(subrole: "AXHostingView", identifier: "widgets-overlay-view") == .ordinary)
}

@Test func rebuiltBannerNodesDoNotReplayAndDistinctNotificationIDsStillArrive() throws {
    let text = try #require(BannerText(summary: "", labels: ["header": "Messages", "title": "Alex", "body": "Hello"], stackingID: nil, installedName: nil))
    #expect(text.appName == "Messages" && text.body == "Hello")
    var arrivals = BannerArrivals()
    #expect(arrivals.update([]).isEmpty)
    #expect(arrivals.update([VisibleBanner(element: 1, text: text)]) == [text])
    #expect(arrivals.update([VisibleBanner(element: 2, text: text)]).isEmpty)
    let firstID = UUID(), secondID = UUID()
    #expect(arrivals.update([VisibleBanner(element: 3, text: text, notificationID: firstID)]) == [text])
    #expect(arrivals.update([VisibleBanner(element: 4, text: text, notificationID: firstID),
                            VisibleBanner(element: 5, text: text, notificationID: secondID)]) == [text])
}

private final class SlowBannerReader: @unchecked Sendable {
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var reads = 0
    private var onMain = false

    var count: Int { lock.withLock { reads } }
    var touchedMain: Bool { lock.withLock { onMain } }

    func read() -> BannerObservation {
        let first = lock.withLock {
            reads += 1
            onMain = onMain || Thread.isMainThread
            return reads == 1
        }
        if first {
            _ = release.wait(timeout: .now() + 4)
            return .accessNeeded
        }
        return .visible([])
    }
}

@Test @MainActor func slowNotificationCenterDoesNotBlockWakeOrPublishCanceledRead() async throws {
    let suite = "notch.banners.wake." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "MirrorVisibleAppBanners")
    let probe = SlowBannerReader()
    let monitor = AppNoticeMonitor(defaults: defaults) { probe.read() }
    defer { monitor.stop(); probe.release.signal() }
    var status = [String]()
    let observation = monitor.$status.sink { status.append($0) }
    defer { observation.cancel() }
    monitor.start()
    for _ in 0..<500 where probe.count == 0 { try await Task.sleep(nanoseconds: 2_000_000) }
    for _ in 0..<20 { monitor.suspend(); monitor.resume() }
    #expect(probe.count == 1 && !probe.touchedMain)
    probe.release.signal()
    for _ in 0..<500 where monitor.status != "Listening for visible banners" { try await Task.sleep(nanoseconds: 2_000_000) }
    #expect(probe.count == 2 && monitor.hasAccess)
    #expect(!status.contains("Allow Notch in Privacy & Security → Accessibility"))
    monitor.stop()
    monitor.suspend()
    monitor.resume()
    await Task.yield()
    #expect(probe.count == 2 && monitor.status == "Paused")
}
