import Darwin
import Foundation
import NotchCore
import Testing
@testable import Turnbell

private func browserReport(pid: pid_t = 71, bundle: String = "com.google.Chrome",
                           youtube: Bool = false, other: Bool = false, stop: Double? = nil,
                           now: Double = 100) -> BrowserPlaybackReport {
    BrowserPlaybackReport(version: 1, youtubePlaying: youtube, otherAudible: other,
        lastYouTubeStop: stop, youtubeTabs: 1, updatedAt: now, browserBundleID: bundle, browserPID: pid)
}

@Test func onlyTheBrowserInstanceWithAConfirmedYouTubePauseIsSuppressed() throws {
    let chrome = try #require(ChromeInstance(bundleID: "com.google.Chrome", pid: 71))
    let second = try #require(ChromeInstance(bundleID: "com.google.Chrome", pid: 72))
    let testing = try #require(ChromeInstance(bundleID: "com.google.chrome.for.testing", pid: 73))
    var filter = BrowserOutputFilter()
    func suppress(_ id: UInt32, owner: ChromeInstance, state: BrowserPlaybackState, now: Double) -> Bool {
        filter.suppress(id, owner: owner, state: state, now: now)
    }
    var tabs = BrowserPlaybackState()
    tabs.add(browserReport(pid: 73, bundle: "com.google.chrome.for.testing", youtube: true))
    #expect(!tabs.regularChromeConnected)
    tabs.add(browserReport(youtube: true))
    #expect(tabs.regularChromeConnected)
    #expect(!suppress(1, owner: chrome, state: tabs, now: 100))
    #expect(!suppress(2, owner: second, state: tabs, now: 100))
    #expect(!suppress(3, owner: testing, state: tabs, now: 100))

    filter.retain(running: [1, 2, 3])
    tabs = BrowserPlaybackState()
    tabs.add(browserReport(stop: 102))
    #expect(suppress(1, owner: chrome, state: tabs, now: 102))
    #expect(!suppress(2, owner: second, state: tabs, now: 102))
    #expect(!suppress(3, owner: testing, state: tabs, now: 102))
    // A connected browser can keep that exact stream open beyond the normal ten seconds.
    #expect(suppress(1, owner: chrome, state: tabs, now: 140))

    filter.retain(running: [2, 3])
    #expect(!suppress(1, owner: chrome, state: tabs, now: 141))
}

@Test func resumesAndOtherAudibleTabsOverridePausedYouTube() throws {
    let chrome = try #require(ChromeInstance(bundleID: "com.google.Chrome", pid: 71))
    var filter = BrowserOutputFilter()
    func suppress(_ id: UInt32, owner: ChromeInstance, state: BrowserPlaybackState, now: Double) -> Bool {
        filter.suppress(id, owner: owner, state: state, now: now)
    }
    for report in [browserReport(youtube: true), browserReport(other: true)] {
        var paused = BrowserPlaybackState()
        paused.add(browserReport(stop: 100))
        #expect(suppress(7, owner: chrome, state: paused, now: 100))
        paused.add(report)
        #expect(!suppress(7, owner: chrome, state: paused, now: 100))
    }
    #expect(!suppress(7, owner: chrome, state: BrowserPlaybackState(), now: 100))
}

@Test @MainActor func browserHostAtomicWriteDisconnectAndStaleReports() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("\(getpid()).json")
    let chrome = try #require(ChromeInstance(bundleID: "com.google.Chrome", pid: 71))
    var latest = BrowserPlaybackState()
    let monitor = BrowserPlaybackMonitor(folder: folder) { state in
        DispatchQueue.main.async { latest = state }
    }
    monitor.start()

    func write(youtube: Bool, now: Double) throws {
        let report = browserReport(youtube: youtube, stop: youtube ? nil : now, now: now)
        try JSONEncoder().encode(report).write(to: file, options: .atomic)
    }
    func saw(_ state: Bool?) async throws -> Bool {
        for _ in 0..<100 {
            if latest.instances[chrome]?.playing == state { return true }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        return false
    }
    let now = Date().timeIntervalSince1970
    try write(youtube: true, now: now)
    try #require(await saw(true))
    try write(youtube: false, now: now)
    try #require(await saw(false))
    try write(youtube: true, now: now - BrowserPlaybackMonitor.lifetime - 2)
    try #require(await saw(nil))
    try write(youtube: true, now: now)
    try #require(await saw(true))
    try FileManager.default.removeItem(at: file)
    try #require(await saw(nil))
    withExtendedLifetime(monitor) {}
}
