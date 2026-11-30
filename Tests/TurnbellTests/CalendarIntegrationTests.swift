import Foundation
import Testing
@testable import Turnbell

private func calendarFixture(_ id: String, externalID: String? = nil, minutes: Int, after now: Date) -> NotchCalendarEvent {
    NotchCalendarEvent(itemID: id, externalID: externalID, title: "Example event",
                       calendarName: "Example calendar", start: now.addingTimeInterval(Double(minutes) * 60))
}

@Test @MainActor func calendarStaysQuietUntilConnectedAndDropsRevokedAccess() async throws {
    let suite = "notch.calendar.test." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let now = Date()
    var requests = 0
    var reads = 0
    var permission = NotchCalendarAccess.undetermined
    let event = calendarFixture("event", minutes: 30, after: now)
    let client = NotchCalendarClient(access: { permission }, request: {
        requests += 1
        permission = .readable
        return true
    }, snapshot: { _ in reads += 1; return (1, [event]) })
    let calendar = CalendarIntegration(client: client, defaults: defaults, clock: { now })
    var cleared = 0
    calendar.onClear = { cleared += 1 }
    calendar.start()
    calendar.refresh()
    #expect(requests == 0 && reads == 0 && !calendar.enabled)
    calendar.connect()
    for _ in 0..<100 where calendar.upcoming.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
    #expect(requests == 1 && reads >= 1 && calendar.upcoming == [event])
    permission = .denied
    let earlierReads = reads
    calendar.refresh()
    for _ in 0..<100 where calendar.actionTitle != "Open Settings" { try await Task.sleep(nanoseconds: 1_000_000) }
    #expect(calendar.upcoming.isEmpty && calendar.actionTitle == "Open Settings")
    #expect(reads == earlierReads && requests == 1)
    calendar.refresh()
    #expect(cleared == 1)
    calendar.disconnect()
    #expect(!calendar.enabled && calendar.actionTitle == "Connect" && cleared == 2)
}

@Test @MainActor func calendarDeduplicatesInvitesAndRepeatsAcrossLaunches() async throws {
    let suite = "notch.calendar.test." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let now = Date()
    var current = now
    let first = calendarFixture("a", externalID: "invitation", minutes: 3, after: now)
    let shared = calendarFixture("b", externalID: "invitation", minutes: 3, after: now)
    let next = calendarFixture("a", externalID: "invitation", minutes: 30, after: now)
    let old = calendarFixture("old", minutes: -1, after: now)
    var readCount = 0
    let client = NotchCalendarClient(access: { .readable }, request: { Issue.record("Unexpected request"); return false },
                                     snapshot: { _ in readCount += 1; return (2, [old, shared, next, first]) })
    var sent: [String] = []
    let initial = CalendarIntegration(client: client, defaults: defaults, clock: { current })
    initial.onReminder = { sent.append($0.id) }
    initial.connect()
    for _ in 0..<100 where sent.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
    #expect(initial.upcoming.map(\.id) == [first.id, next.id])
    #expect(sent == [first.id])
    // A second owner reads the same local reminder ledger after a relaunch.
    let restarted = CalendarIntegration(client: client, defaults: defaults, clock: { current })
    restarted.onReminder = { sent.append($0.id) }
    restarted.start()
    for _ in 0..<100 where restarted.upcoming.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
    #expect(readCount >= 2 && sent == [first.id])
    current = now.addingTimeInterval(26 * 60)
    restarted.refresh()
    for _ in 0..<100 where sent.count < 2 { try await Task.sleep(nanoseconds: 1_000_000) }
    #expect(sent == [first.id, next.id] && restarted.upcoming == [next])
    #expect(defaults.dictionary(forKey: "calendarReminderOccurrences")?.keys.sorted() == [next.id])
    restarted.disconnect()
    initial.disconnect()
}

@Test func calendarLinkIncludesOccurrenceInUTCAndEscapesItemIdentifier() {
    let event = NotchCalendarEvent(itemID: "test/id?#", externalID: nil, title: "", calendarName: "Home",
                                  start: Date(timeIntervalSince1970: 0))
    #expect(event.title == "Untitled event")
    #expect(event.calendarURL?.absoluteString == "ical://ekevent/19700101T000000Z/test%2Fid%3F%23?method=show&options=more")
}

@Test @MainActor func wakingCalendarCoalescesWhilePreSleepReadIsStillReturning() async throws {
    let suite = "notch.calendar.wake." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let now = Date()
    let stale = calendarFixture("before sleep", minutes: 3, after: now)
    let fresh = calendarFixture("after wake", minutes: 3, after: now)
    var reads = 0
    var releaseOldRead: CheckedContinuation<Void, Never>?
    let client = NotchCalendarClient(access: { .readable }, request: {
        Issue.record("Recovery requested permission"); return false
    }, snapshot: { _ in
        reads += 1
        if reads == 1 {
            await withCheckedContinuation { releaseOldRead = $0 }
            return (1, [stale])
        }
        return (1, [fresh])
    })
    let calendar = CalendarIntegration(client: client, defaults: defaults, clock: { now })
    var delivered: [String] = []
    calendar.onReminder = { delivered.append($0.id) }
    calendar.connect()
    defer { calendar.disconnect(); releaseOldRead?.resume() }
    for _ in 0..<500 where releaseOldRead == nil { try await Task.sleep(nanoseconds: 2_000_000) }
    let first = try #require(releaseOldRead)
    for _ in 0..<20 {
        calendar.suspend()
        calendar.refresh()
        calendar.resume()
    }
    #expect(reads == 1 && delivered.isEmpty)
    releaseOldRead = nil
    first.resume()
    for _ in 0..<500 where delivered.isEmpty { try await Task.sleep(nanoseconds: 2_000_000) }
    #expect(calendar.upcoming == [fresh] && delivered == [fresh.id] && reads == 2)
    calendar.suspend()
    calendar.disconnect()
    calendar.resume()
    #expect(!calendar.enabled && calendar.upcoming.isEmpty)
}

@Test @MainActor func calendarPermissionCompletedDuringSleepFinishesOnceAfterWake() async throws {
    let suite = "notch.calendar.permission.wake." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var permission = NotchCalendarAccess.undetermined
    var finishRequest: CheckedContinuation<Bool, Never>?
    var completions = 0
    var reads = 0
    let client = NotchCalendarClient(access: { permission }, request: {
        let answer = await withCheckedContinuation { finishRequest = $0 }
        permission = answer ? .readable : .denied
        return answer
    }, snapshot: { _ in reads += 1; return (1, []) })
    let calendar = CalendarIntegration(client: client, defaults: defaults)
    defer { calendar.disconnect(); finishRequest?.resume(returning: false) }
    calendar.connect { completions += 1 }
    for _ in 0..<500 where finishRequest == nil { try await Task.sleep(nanoseconds: 2_000_000) }
    let request = try #require(finishRequest)
    calendar.suspend()
    finishRequest = nil
    request.resume(returning: true)
    for _ in 0..<500 where permission != .readable { try await Task.sleep(nanoseconds: 2_000_000) }
    #expect(completions == 0 && reads == 0)
    calendar.resume()
    calendar.resume()
    for _ in 0..<500 where reads == 0 { try await Task.sleep(nanoseconds: 2_000_000) }
    #expect(completions == 1 && reads == 1)
}
