import AppKit
import Combine
import CryptoKit
import EventKit

struct NotchCalendarEvent: Identifiable, Equatable {
    let id: String
    let title: String
    let calendarName: String
    let start: Date
    let calendarItemID: String

    init(itemID: String, externalID: String?, title: String, calendarName: String, start: Date) {
        calendarItemID = itemID
        self.title = title.isEmpty ? "Untitled event" : title
        self.calendarName = calendarName
        self.start = start
        // A repeating series shares its identifier. Copies of one invitation can exist
        // on multiple calendars. Persist only the digest of this particular occurrence.
        let identifier = externalID.flatMap { $0.isEmpty ? nil : $0 } ?? itemID
        let occurrence = identifier + "\n" + String(Int64(start.timeIntervalSince1970))
        id = SHA256.hash(data: Data(occurrence.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var calendarURL: URL? {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.calendar = Calendar(identifier: .gregorian)
        stamp.timeZone = TimeZone(secondsFromGMT: 0)
        stamp.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let item = calendarItemID.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        return URL(string: "ical://ekevent/\(stamp.string(from: start))/\(item)?method=show&options=more")
    }
}

enum NotchCalendarAccess { case undetermined, readable, writeOnly, denied, restricted }

private actor CalendarReader {
    private lazy var store = EKEventStore()

    func request() async throws -> Bool {
        if #available(macOS 14, *) {
            return try await store.requestFullAccessToEvents()
        } else {
            return try await store.requestAccess(to: .event)
        }
    }

    func snapshot(at now: Date) -> (Int, [NotchCalendarEvent]) {
        let calendars = store.calendars(for: .event)
        guard !calendars.isEmpty else { return (0, []) }
        let end = now.addingTimeInterval(24 * 3600)
        let predicate = store.predicateForEvents(withStart: now, end: end, calendars: calendars)
        let events = store.events(matching: predicate).compactMap { event -> NotchCalendarEvent? in
            guard !event.isAllDay, event.status != .canceled, let start = event.startDate,
                  start >= now, start < end, !event.calendarItemIdentifier.isEmpty,
                  event.attendees?.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) != true
            else { return nil }
            return NotchCalendarEvent(itemID: event.calendarItemIdentifier, externalID: event.calendarItemExternalIdentifier,
                                      title: event.title ?? "", calendarName: event.calendar.title, start: start)
        }
        return (calendars.count, events)
    }
}

struct NotchCalendarClient {
    var access: () -> NotchCalendarAccess
    var request: () async throws -> Bool
    var snapshot: (Date) async -> (Int, [NotchCalendarEvent])

    static let system: Self = {
        let reader = CalendarReader()
        return Self(access: {
            let status = EKEventStore.authorizationStatus(for: .event)
            if #available(macOS 14, *) {
                if status == .fullAccess { return .readable }
                if status == .writeOnly { return .writeOnly }
            } else if status == .authorized { return .readable }
            switch status {
            case .notDetermined: return .undetermined
            case .denied: return .denied
            default: return .restricted
            }
        }, request: { try await reader.request() }, snapshot: { await reader.snapshot(at: $0) })
    }()
}

@MainActor
final class CalendarIntegration: ObservableObject {
    static let shared = CalendarIntegration()
    @Published private(set) var enabled: Bool
    @Published private(set) var upcoming: [NotchCalendarEvent] = []
    @Published private(set) var statusText = "Connect to see events from your Mac’s calendars."
    @Published private(set) var actionTitle: String? = "Connect"
    var onReminder: ((NotchCalendarEvent) -> Void)?
    var onClear: (() -> Void)?

    private let client: NotchCalendarClient
    private let defaults: UserDefaults
    private let clock: () -> Date
    private var observerTokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var timer: Timer?
    private var readTask: Task<Void, Never>?
    private var pendingRefresh = false
    private var requesting = false
    private var generation = 0
    private static let enabledKey = "calendarEventsEnabled"
    private static let reminderKey = "calendarReminderOccurrences"

    init(client: NotchCalendarClient = .system, defaults: UserDefaults = .standard, clock: @escaping () -> Date = Date.init) {
        self.client = client
        self.defaults = defaults
        self.clock = clock
        enabled = defaults.bool(forKey: Self.enabledKey)
    }

    func start() {
        guard observerTokens.isEmpty else { return }
        for (center, name) in [(NotificationCenter.default, .EKEventStoreChanged),
                               (NotificationCenter.default, NSApplication.didBecomeActiveNotification),
                               (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            observerTokens.append((center, token))
        }
        refresh()
    }

    func connect(then finish: (() -> Void)? = nil) {
        guard !requesting else { return }
        enabled = true
        defaults.set(true, forKey: Self.enabledKey)
        switch client.access() {
        case .readable, .restricted: refresh(); finish?()
        case .denied, .writeOnly:
            refresh()
            openSettings("com.apple.preference.security?Privacy_Calendars")
            finish?()
        case .undetermined:
            requesting = true
            statusText = "Waiting for Calendar access…"
            actionTitle = nil
            let ticket = generation
            Task {
                var errorMessage: String?
                do { _ = try await client.request() }
                catch { errorMessage = error.localizedDescription }
                guard ticket == generation else { return }
                requesting = false
                refresh()
                if let errorMessage, client.access() == .undetermined { statusText = errorMessage }
                finish?()
            }
        }
    }

    func disconnect() {
        guard enabled else { return }
        enabled = false
        defaults.set(false, forKey: Self.enabledKey)
        generation += 1
        requesting = false
        refresh()
        onClear?()
    }

    func refresh() {
        guard !requesting else { return }
        let access = enabled ? client.access() : nil
        guard access == .readable else {
            let lostCalendarAccess = enabled && (timer != nil || !upcoming.isEmpty)
            readTask?.cancel()
            readTask = nil
            pendingRefresh = false
            timer?.invalidate()
            timer = nil
            if !upcoming.isEmpty { upcoming = [] }
            switch access {
            case .none: updateStatus("Connect to see events from your Mac’s calendars.", action: "Connect")
            case .denied: updateStatus("Calendar access is off in System Settings.", action: "Open Settings")
            case .restricted: updateStatus("Calendar access is restricted on this Mac.", action: nil)
            case .writeOnly: updateStatus("Allow full Calendar access to read upcoming events.", action: "Open Settings")
            default: updateStatus("Allow Calendar access to see upcoming events.", action: "Allow access")
            }
            if lostCalendarAccess { onClear?() }
            return
        }
        if timer == nil {
            let tick = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            tick.fireDate = Date(timeIntervalSinceNow: 60)
            tick.tolerance = 3
            RunLoop.main.add(tick, forMode: .common)
            timer = tick
        }
        guard readTask == nil else { pendingRefresh = true; return }
        let started = clock()
        readTask = Task {
            let (count, events) = await client.snapshot(started)
            guard !Task.isCancelled else { return }
            readTask = nil
            guard enabled, client.access() == .readable else { refresh(); return }
            let now = clock()
            var seen = Set<String>()
            let sorted = events.sorted { ($0.start, $0.title, $0.calendarItemID) < ($1.start, $1.title, $1.calendarItemID) }
            let upcomingEvents = sorted.filter { $0.start >= now && seen.insert($0.id).inserted }
            if upcomingEvents != upcoming { upcoming = upcomingEvents }
            let sources = count == 1 ? "1 synced calendar" : "\(count) synced calendars"
            if count == 0 {
                updateStatus("No calendars synced. Add an account in Internet Accounts.", action: nil)
            } else if upcomingEvents.isEmpty {
                updateStatus("No timed events in the next 24 hours across \(sources).", action: nil)
            } else {
                updateStatus("Reading \(sources).", action: nil)
            }
            sendReminders(at: now)
            if pendingRefresh { pendingRefresh = false; refresh() }
        }
    }

    private func sendReminders(at now: Date) {
        guard let onReminder else { return }
        let existing = defaults.dictionary(forKey: Self.reminderKey) as? [String: Double] ?? [:]
        var delivered = existing.filter { $0.value >= now.timeIntervalSince1970 }
        let due = upcoming.filter { $0.start <= now.addingTimeInterval(5 * 60) && delivered[$0.id] == nil }
        for event in due { delivered[event.id] = event.start.timeIntervalSince1970 }
        if delivered != existing { defaults.set(delivered, forKey: Self.reminderKey) }
        for event in due { onReminder(event) }
    }

    private func updateStatus(_ text: String, action: String?) {
        if text != statusText { statusText = text }
        if action != actionTitle { actionTitle = action }
    }

    func open(_ event: NotchCalendarEvent) {
        if let url = event.calendarURL { NSWorkspace.shared.open(url) }
    }

    func openGoogleAccounts() { openSettings("com.apple.Internet-Accounts-Settings.extension") }

    private func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }

    deinit {
        readTask?.cancel()
        timer?.invalidate()
        for (center, token) in observerTokens { center.removeObserver(token) }
    }
}
