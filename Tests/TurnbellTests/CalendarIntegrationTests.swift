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
