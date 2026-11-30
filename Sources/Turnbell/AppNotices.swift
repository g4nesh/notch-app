import AppKit
import ApplicationServices

struct AppNotice: Identifiable, Equatable {
    let id = UUID()
    let appName: String
    let title: String
    let body: String
    let receivedAt: Date
    let bundleIdentifier: String?
}

// Notification Center uses individually labelled text on some versions, and one
// attributed accessibility description containing app, title and body on others.
struct BannerText: Hashable {
    let appName: String
    let title: String
    let body: String
    private(set) var bundleIdentifier: String?

    init?(summary: String, labels: [String: String], stackingID: String?, installedName: String?) {
        func clean(_ string: String?) -> String {
            (string ?? "").replacingOccurrences(of: "\u{FFFC}", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        }
        let text = clean(summary)
        let delimiter = text.range(of: ", ")
        let first = clean(delimiter.map { String(text[..<$0.lowerBound]) } ?? text)
        let labelledApp = labels["appName"] ?? labels["app"]
        let source = clean(labelledApp ?? installedName ?? (first.isEmpty ? labels["header"] : first))
        guard !source.isEmpty else { return nil }
        let firstIsApp = first.caseInsensitiveCompare(source) == .orderedSame
            || (Self.knownBundle(for: first).map { $0 == Self.bundleID(in: stackingID) } ?? false)
        let content = firstIsApp ? (delimiter.map { String(text[$0.upperBound...]) } ?? "") : text
        let pieces = content.components(separatedBy: ", ")
        let labelledTitle = clean(labels["title"])
        let heading = labelledTitle.isEmpty ? clean(pieces.first) : labelledTitle
        let labelledBody = [labels["subtitle"], labels["body"]].map(clean).filter { !$0.isEmpty }.joined(separator: "\n")
        let detail: String
        if !labelledBody.isEmpty { detail = labelledBody }
        else if !labelledTitle.isEmpty, content.hasPrefix(labelledTitle) {
            detail = String(content.dropFirst(labelledTitle.count)).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
        } else { detail = clean(pieces.dropFirst().joined(separator: ", ")) }
        // An app-only placeholder can precede the populated banner by one layout pass.
        guard !heading.isEmpty || !detail.isEmpty else { return nil }
        appName = String(source.prefix(100))
        title = String((heading.isEmpty ? source : heading).prefix(240))
        body = String(detail.prefix(600))
        bundleIdentifier = Self.bundleID(in: stackingID) ?? Self.knownBundle(for: appName)
    }

    mutating func resolveRunningAppIfNeeded() {
        if bundleIdentifier == nil {
            bundleIdentifier = NSWorkspace.shared.runningApplications.first {
                $0.localizedName?.caseInsensitiveCompare(appName) == .orderedSame
            }?.bundleIdentifier
        }
    }

    static func knownBundle(for name: String) -> String? {
        switch name.lowercased() {
        case "messages", "imessage": return "com.apple.MobileSMS"
        case "chatgpt", "dot", "chatgpt dot", "codex": return "com.openai.codex"
        case "google chrome", "chrome": return "com.google.Chrome"
        case "safari": return "com.apple.Safari"
        case "slack": return "com.tinyspeck.slackmacgap"
        case "discord": return "com.hnc.Discord"
        case "mail": return "com.apple.mail"
        case "calendar": return "com.apple.iCal"
        default: return nil
        }
    }

    static func bundleID(in stackingID: String?) -> String? {
        guard let stackingID else { return nil }
        // Some OS versions prefix the bundle identifier with a notification-group label.
        let token = stackingID.range(of: #"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$"#, options: .regularExpression)
        return token.map { String(stackingID[$0]) }
    }
}

struct VisibleBanner: Hashable {
    let element: UInt
    let text: BannerText
    var notificationID: UUID?
}

struct BannerArrivals {
    private struct Key: Hashable {
        let id: UUID?
        let text: BannerText
    }
    private var previous: [Key: Int]?

    mutating func update(_ visible: [VisibleBanner]) -> [BannerText] {
        var counts: [Key: Int] = [:]
        var seen = Set<VisibleBanner>()
        var arrivals: [BannerText] = []
        for item in visible where seen.insert(item).inserted {
            let key = Key(id: item.notificationID, text: item.text)
            // Newer banners expose a stable UUID. With only rendered text to go on,
            // compare simultaneous counts so a SwiftUI element rebuild isn't an arrival.
            if item.notificationID != nil, counts[key] != nil { continue }
            counts[key, default: 0] += 1
            if let previous, counts[key, default: 0] > previous[key, default: 0] { arrivals.append(item.text) }
        }
        previous = counts
        return arrivals
    }
}

enum NotificationNodeKind {
    case content, excludedWindow, ordinary

    static func classify(subrole: String?, identifier: String?) -> Self {
        if identifier == "widget-editor-button" || identifier?.hasPrefix("widget-local:") == true { return .excludedWindow }
        switch subrole {
        case "AXNotificationCenterAlert", "AXNotificationCenterBanner", "AXNotificationCenterBannerStack",
             "AXNotificationCenterAlertStack", "AXNotificationCenterBannerWindow", "AXNotificationCenterNotification":
            return .content
        default:
            return .ordinary
        }
    }
}

enum BannerObservation {
    case accessNeeded, locked, unavailable, centerOpen, visible([VisibleBanner])

    var hasAccess: Bool {
        if case .accessNeeded = self { return false }
        return true
    }

    fileprivate static func read() -> Self {
        guard AXIsProcessTrusted() else { return .accessNeeded }
        guard NotificationBannerReader.sessionVisible else { return .locked }
        guard let center = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first else {
            return .unavailable
        }
        guard !center.isActive else { return .centerOpen }
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return .unavailable }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return .unavailable }
        let screens = displays.prefix(Int(count)).map(CGDisplayBounds)
        guard let banners = NotificationBannerReader().visible(pid: center.processIdentifier, screens: screens) else { return .unavailable }
        guard AXIsProcessTrusted() else { return .accessNeeded }
        guard NotificationBannerReader.sessionVisible else { return .locked }
        guard !center.isActive else { return .centerOpen }
        return .visible(banners)
    }
}

private final class NotificationBannerReader {
    private let deadline = DispatchTime.now() + .milliseconds(850)
    private var failed = false
    private var canRead: Bool { !failed && !Task.isCancelled && DispatchTime.now() < deadline }

    static var sessionVisible: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["kCGSSessionOnConsoleKey"] as? Bool == true && session["CGSSessionScreenIsLocked"] as? Bool != true
    }

    func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard canRead else { return nil }
        // AX sets the timeout per element. Child nodes do not inherit the setting on the app.
        AXUIElementSetMessagingTimeout(element, 0.15)
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &result)
        if status == .cannotComplete { failed = true }
        return status == .success ? result : nil
    }

    func string(_ element: AXUIElement, _ attribute: String) -> String? {
        guard let raw = value(element, attribute) else { return nil }
        return (raw as? String) ?? (raw as? NSAttributedString)?.string
    }

    func rect(_ element: AXUIElement) -> CGRect? {
        guard let p = value(element, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = value(element, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    func children(_ element: AXUIElement) -> [AXUIElement] {
        if let visible = value(element, kAXVisibleChildrenAttribute) as? [AXUIElement] { return visible }
        let direct = value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        return direct.isEmpty ? (value(element, "AXOrderedChildren") as? [AXUIElement] ?? []) : direct
    }

    private func bannerNodes(in window: AXUIElement) -> [AXUIElement] {
        var visited = Set<AXUIElement>()
        var excluded = false
        func collect(_ node: AXUIElement, depth: Int) -> [AXUIElement] {
            guard canRead, !excluded, visited.insert(node).inserted else { return [] }
            guard depth <= 15, visited.count <= 256 else { excluded = true; return [] }
            guard value(node, "AXHidden") as? Bool != true else { return [] }
            let kind = NotificationNodeKind.classify(subrole: string(node, kAXSubroleAttribute),
                                                      identifier: string(node, kAXIdentifierAttribute))
            guard kind != .excludedWindow else { excluded = true; return [] }
            // Some banner windows and stacks wrap the actual banner. Prefer the deepest
            // recognised element and avoid displaying the wrapper as an additional card.
            let nested = children(node).flatMap { collect($0, depth: depth + 1) }
            return nested.isEmpty && kind == .content ? [node] : nested
        }
        let nodes = collect(window, depth: 0)
        // An unfocused history panel can expose exactly the same alert subroles.
        // Classify the whole host before reading any titles or descriptions.
        return excluded ? [] : nodes
    }

    // Read only the text belonging to visible alert/banner elements, never notification history or desktop widgets.
    func visible(pid: pid_t, screens: [CGRect]) -> [VisibleBanner]? {
        let center = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(center, 0.15)
        var windowValue: CFTypeRef?
        let windowResult = AXUIElementCopyAttributeValue(center, kAXWindowsAttribute as CFString, &windowValue)
        if windowResult == .noValue { return [] }
        guard windowResult == .success, let windows = windowValue as? [AXUIElement] else { return nil }
        let focusedWindow = value(center, kAXFocusedWindowAttribute)
        var banners: [VisibleBanner] = []
        for window in windows {
            guard canRead else { return nil }
            // The open, focused Notification Center panel contains historical notifications.
            if let focusedWindow, CFEqual(focusedWindow, window) { continue }
            guard let bounds = rect(window), screens.contains(where: { $0.intersects(bounds) }) else { continue }
            for node in bannerNodes(in: window) {
                guard let box = rect(node), screens.contains(where: { $0.intersects(box) }), let text = readText(node) else { continue }
                let id = string(node, kAXIdentifierAttribute).flatMap(UUID.init(uuidString:))
                banners.append(VisibleBanner(element: CFHash(node), text: text, notificationID: id))
            }
        }
        return canRead ? banners : nil
    }

    private func readText(_ element: AXUIElement) -> BannerText? {
        let stacking = string(element, "AXStackingIdentifier")
        let summary = string(element, "AXAttributedDescription") ?? string(element, kAXDescriptionAttribute) ?? ""
        var labels: [String: String] = [:]
        for child in children(element) where string(child, kAXRoleAttribute) == kAXStaticTextRole {
            if let id = string(child, kAXIdentifierAttribute), let text = string(child, kAXValueAttribute) { labels[id] = text }
        }
        let installedName = BannerText.bundleID(in: stacking).flatMap { id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { $0.deletingPathExtension().lastPathComponent }
        }
        var text = BannerText(summary: summary, labels: labels, stackingID: stacking, installedName: installedName)
        text?.resolveRunningAppIfNeeded()
        return text
    }
}

@MainActor final class AppNoticeMonitor: ObservableObject {
    @Published private(set) var enabled: Bool
    @Published private(set) var status: String
    @Published private(set) var latest: AppNotice?
    @Published private(set) var hasAccess = false
    var onNotice: ((AppNotice) -> Void)?
    var onClear: (() -> Void)?

    private let defaults: UserDefaults
    private let setting = "MirrorVisibleAppBanners"
    private var arrivals = BannerArrivals()
    private var reader: Task<Void, Never>?
    private var wantsPolling = false
    private var suspended = false
    private let read: @Sendable () -> BannerObservation

    init(defaults: UserDefaults = .standard, read: @escaping @Sendable () -> BannerObservation = { BannerObservation.read() }) {
        self.read = read
        self.defaults = defaults
        let shouldListen = defaults.bool(forKey: setting)
        enabled = shouldListen
        status = shouldListen ? "Checking Accessibility access…" : "Off"
    }

    func start() {
        wantsPolling = true
        startIfNeeded()
    }

    private func startIfNeeded() {
        guard wantsPolling, enabled, !suspended, reader == nil else { return }
        let read = self.read
        reader = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                let observation = read()
                guard let self else { return }
                await self.apply(observation)
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
            }
            await self?.readerStopped()
        }
    }

    private func readerStopped() {
        reader = nil
        // If wake arrived during an outstanding AX call, resume once that call returns.
        startIfNeeded()
    }

    func suspend() {
        suspended = true
        pausePolling()
    }

    func resume() {
        suspended = false
        startIfNeeded()
    }

    func stop() {
        wantsPolling = false
        pausePolling()
    }

    private func pausePolling() {
        reader?.cancel()
        clear()
        updateStatus(enabled ? "Paused" : "Off")
    }

    func connect() {
        enabled = true
        defaults.set(true, forKey: setting)
        if !hasAccess {
            Task.detached(priority: .userInitiated) {
                let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
            }
        }
        start()
    }

    func disconnect() {
        enabled = false
        defaults.set(false, forKey: setting)
        stop()
    }

    private func clear() {
        arrivals = BannerArrivals()
        if latest != nil { latest = nil; onClear?() }
    }

    private func apply(_ observation: BannerObservation) {
        guard !Task.isCancelled, wantsPolling, enabled, !suspended else { return }
        if hasAccess != observation.hasAccess { hasAccess = observation.hasAccess }
        let visible: [VisibleBanner]
        switch observation {
        case .accessNeeded:
            clear()
            updateStatus("Allow Notch in Privacy & Security → Accessibility")
            return
        case .locked:
            clear()
            updateStatus("Paused while the screen is locked")
            return
        case .unavailable:
            updateStatus("Waiting for Notification Center")
            return
        case .centerOpen:
            arrivals = BannerArrivals()
            updateStatus("Paused while Notification Center is open")
            return
        case .visible(let banners):
            visible = banners
        }
        updateStatus("Listening for visible banners")
        for text in arrivals.update(visible) {
            let notice = AppNotice(appName: text.appName, title: text.title, body: text.body, receivedAt: Date(), bundleIdentifier: text.bundleIdentifier)
            guard notice.bundleIdentifier != Bundle.main.bundleIdentifier || notice.bundleIdentifier == nil else { continue }
            latest = notice
            onNotice?(notice)
        }
    }

    private func updateStatus(_ message: String) { if status != message { status = message } }

    @discardableResult func open(_ notice: AppNotice) -> Bool {
        guard let id = notice.bundleIdentifier, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return false }
        return NSWorkspace.shared.open(url)
    }

    deinit { reader?.cancel() }
}
