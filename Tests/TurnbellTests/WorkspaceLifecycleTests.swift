import AppKit
import Testing
@testable import Turnbell

@Test @MainActor func overlappingPowerAndSessionNotificationsProduceOneRecovery() {
    let center = NotificationCenter()
    var changes: [Bool] = []
    let lifecycle = WorkspaceLifecycle(center: center) { changes.append($0) }
    for _ in 0..<25 {
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            center.post(name: name, object: nil)
        }
        #expect(lifecycle.isSuspended)
        center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(!lifecycle.isSuspended)
    }
    #expect(changes == Array(repeating: [true, false], count: 25).flatMap { $0 })
}

@Test @MainActor func directOpenRecoversMissingWakeAndRespectsInactiveSession() {
    let center = NotificationCenter()
    var changes: [Bool] = []
    let lifecycle = WorkspaceLifecycle(center: center) { changes.append($0) }
    center.post(name: NSWorkspace.willSleepNotification, object: nil)
    center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
    lifecycle.userDidOpen()
    lifecycle.userDidOpen()
    #expect(changes == [true, false])
    center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
    lifecycle.userDidOpen()
    #expect(lifecycle.isSuspended)
    center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
    #expect(changes == [true, false, true, false])
}

@Test @MainActor func oneWakeNotificationRecoversAnAwakeDisplayAndIgnoresLaterSleep() async throws {
    let center = NotificationCenter()
    var changes: [Bool] = []
    let lifecycle = WorkspaceLifecycle(center: center, displayIsAwake: { true }) { changes.append($0) }
    for wake in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        center.post(name: wake, object: nil)
        let limit = ContinuousClock.now + .seconds(12)
        while lifecycle.isSuspended && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(25)) }
        try #require(!lifecycle.isSuspended)
    }
    center.post(name: NSWorkspace.willSleepNotification, object: nil)
    center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
    center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
    try await Task.sleep(for: .milliseconds(400))
    #expect(lifecycle.isSuspended)
    #expect(changes == [true, false, true, false, true])
}

@Test @MainActor func lateExternalDisplayRecoversWithoutAClickOrSecondWakeNotification() async throws {
    actor Display {
        var checks = 0
        func ready() -> Bool { checks += 1; return checks >= 6 }
    }
    let display = Display()
    let center = NotificationCenter()
    var changes: [Bool] = []
    let lifecycle = WorkspaceLifecycle(center: center, displayIsAwake: { await display.ready() }) { changes.append($0) }
    center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
    center.post(name: NSWorkspace.willSleepNotification, object: nil)
    center.post(name: NSWorkspace.didWakeNotification, object: nil)
    let limit = ContinuousClock.now + .seconds(18)
    while lifecycle.isSuspended && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(50)) }
    #expect(await display.checks == 6)
    #expect(changes == [true, false])
}
