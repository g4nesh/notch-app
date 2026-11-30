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

    func access() -> NotchCalendarAccess {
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
    }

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
    var access: () async -> NotchCalendarAccess
    var request: () async throws -> Bool
    var snapshot: (Date) async -> (Int, [NotchCalendarEvent])

    static let system: Self = {
        let reader = CalendarReader()
        return Self(access: { await reader.access() }, request: { try await reader.request() }, snapshot: { await reader.snapshot(at: $0) })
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
    private var suspended = false
    private var generation = 0
    private var connectionAfterWake: (() -> Void)?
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
        let center = NotificationCenter.default
        for name in [Notification.Name.EKEventStoreChanged, NSApplication.didBecomeActiveNotification] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            observerTokens.append((center, token))
        }
        refresh()
    }

    func connect(then finish: (() -> Void)? = nil) {
        guard !requesting, !suspended else { return }
        enabled = true
        defaults.set(true, forKey: Self.enabledKey)
        requesting = true
        let ticket = generation
        Task {
            // Authorization can require IPC to TCC, including while macOS is restoring services.
            let permission = await client.access()
            guard ticket == generation else { return }
            if suspended {
                requesting = false
                connectionAfterWake = { [weak self] in self?.connect(then: finish) }
                return
            }
            var errorMessage: String?
            switch permission {
            case .readable, .restricted: break
            case .denied, .writeOnly:
                openSettings("com.apple.preference.security?Privacy_Calendars")
            case .undetermined:
                updateStatus("Waiting for Calendar access…", action: nil)
                do { _ = try await client.request() }
                catch { errorMessage = error.localizedDescription }
            }
            guard ticket == generation else { return }
            requesting = false
            if suspended {
                connectionAfterWake = finish
                return
            }
            if let errorMessage {
                updateStatus(errorMessage, action: "Allow access")
            } else {
                refresh()
            }
            finish?()
        }
    }

    func disconnect() {
        guard enabled else { return }
        enabled = false
        defaults.set(false, forKey: Self.enabledKey)
        generation += 1
        requesting = false
        connectionAfterWake = nil
        invalidateReads()
        if !upcoming.isEmpty { upcoming = [] }
        updateStatus("Connect to see events from your Mac’s calendars.", action: "Connect")
        onClear?()
    }

    func suspend() {
        guard !suspended else { return }
        suspended = true
        invalidateReads()
    }

    func resume() {
        guard suspended else { return }
        suspended = false
        let finish = connectionAfterWake
        connectionAfterWake = nil
        finish?()
        refresh()
    }

    private func invalidateReads() {
        readTask?.cancel()
        pendingRefresh = false
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        guard enabled, !requesting, !suspended else { return }
        guard readTask == nil else { pendingRefresh = true; return }
        let started = clock()
        readTask = Task {
            defer {
                readTask = nil
                if pendingRefresh { pendingRefresh = false; refresh() }
            }
            guard !Task.isCancelled else { return }
            let access = await client.access()
            guard !Task.isCancelled else { return }
            guard access == .readable else { accessUnavailable(access); return }
            scheduleRefresh()
            let (count, events) = await client.snapshot(started)
            guard !Task.isCancelled else { return }
            let currentAccess = await client.access()
            guard !Task.isCancelled else { return }
            guard currentAccess == .readable else { accessUnavailable(currentAccess); return }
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
        }
    }

    private func scheduleRefresh() {
        guard timer == nil else { return }
        let tick = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        tick.fireDate = Date(timeIntervalSinceNow: 60)
        tick.tolerance = 3
        RunLoop.main.add(tick, forMode: .common)
        timer = tick
    }

    private func accessUnavailable(_ access: NotchCalendarAccess) {
        let lostAccess = timer != nil || !upcoming.isEmpty
        timer?.invalidate()
        timer = nil
        if !upcoming.isEmpty { upcoming = [] }
        switch access {
        case .denied: updateStatus("Calendar access is off in System Settings.", action: "Open Settings")
        case .restricted: updateStatus("Calendar access is restricted on this Mac.", action: nil)
        case .writeOnly: updateStatus("Allow full Calendar access to read upcoming events.", action: "Open Settings")
        default: updateStatus("Allow Calendar access to see upcoming events.", action: "Allow access")
        }
        if lostAccess { onClear?() }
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
