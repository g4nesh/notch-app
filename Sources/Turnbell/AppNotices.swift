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
    let bundleIdentifier: String?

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

private enum NotificationBannerReader {
    static var sessionVisible: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["kCGSSessionOnConsoleKey"] as? Bool == true && session["CGSSessionScreenIsLocked"] as? Bool != true
    }

    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        guard let raw = value(element, attribute) else { return nil }
        return (raw as? String) ?? (raw as? NSAttributedString)?.string
    }

    static func rect(_ element: AXUIElement) -> CGRect? {
        guard let p = value(element, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = value(element, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        if let visible = value(element, kAXVisibleChildrenAttribute) as? [AXUIElement] { return visible }
        let direct = value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        return direct.isEmpty ? (value(element, "AXOrderedChildren") as? [AXUIElement] ?? []) : direct
    }

    private static func bannerNodes(in window: AXUIElement) -> [AXUIElement] {
        var visited = Set<AXUIElement>()
        var excluded = false
        func collect(_ node: AXUIElement, depth: Int) -> [AXUIElement] {
            guard !excluded, visited.insert(node).inserted else { return [] }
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
    static func visible(pid: pid_t, screens: [CGRect]) -> [VisibleBanner]? {
        guard AXIsProcessTrusted(), sessionVisible else { return nil }
        let center = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(center, 0.2)
        var windowValue: CFTypeRef?
        let windowResult = AXUIElementCopyAttributeValue(center, kAXWindowsAttribute as CFString, &windowValue)
        if windowResult == .noValue { return [] }
        guard windowResult == .success, let windows = windowValue as? [AXUIElement] else { return nil }
        let focusedWindow = value(center, kAXFocusedWindowAttribute)
        var banners: [VisibleBanner] = []
        for window in windows {
            // The open, focused Notification Center panel contains historical notifications.
            if let focusedWindow, CFEqual(focusedWindow, window) { continue }
            guard let bounds = rect(window), screens.contains(where: { $0.intersects(bounds) }) else { continue }
            for node in bannerNodes(in: window) {
                guard let box = rect(node), screens.contains(where: { $0.intersects(box) }), let text = readText(node) else { continue }
                let id = string(node, kAXIdentifierAttribute).flatMap(UUID.init(uuidString:))
                banners.append(VisibleBanner(element: CFHash(node), text: text, notificationID: id))
            }
        }
        return banners
    }

    private static func readText(_ element: AXUIElement) -> BannerText? {
        let stacking = string(element, "AXStackingIdentifier")
        let summary = string(element, "AXAttributedDescription") ?? string(element, kAXDescriptionAttribute) ?? ""
        var labels: [String: String] = [:]
        for child in children(element) where string(child, kAXRoleAttribute) == kAXStaticTextRole {
            if let id = string(child, kAXIdentifierAttribute), let text = string(child, kAXValueAttribute) { labels[id] = text }
        }
        let installedName = BannerText.bundleID(in: stacking).flatMap { id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { $0.deletingPathExtension().lastPathComponent }
        }
        return BannerText(summary: summary, labels: labels, stackingID: stacking, installedName: installedName)
    }
}

@MainActor final class AppNoticeMonitor: ObservableObject {
    @Published private(set) var enabled: Bool
    @Published private(set) var status: String
    @Published private(set) var latest: AppNotice?
    var hasAccess: Bool { AXIsProcessTrusted() }
    var onNotice: ((AppNotice) -> Void)?
    var onClear: (() -> Void)?

    private let defaults: UserDefaults
    private let setting = "MirrorVisibleAppBanners"
    private var arrivals = BannerArrivals()
    private var reader: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let shouldListen = defaults.bool(forKey: setting)
        enabled = shouldListen
        status = shouldListen ? "Checking Accessibility access…" : "Off"
    }

    func start() {
        guard enabled, reader == nil else { return }
        reader = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func stop() {
        reader?.cancel()
        reader = nil
        clear()
        status = enabled ? "Paused" : "Off"
    }

    func connect() {
        enabled = true
        defaults.set(true, forKey: setting)
        if !hasAccess {
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
            status = "Allow Notch in Privacy & Security → Accessibility"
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

    private func refresh() async {
        guard hasAccess else { clear(); updateStatus("Allow Notch in Privacy & Security → Accessibility"); return }
        guard NotificationBannerReader.sessionVisible else { clear(); updateStatus("Paused while the screen is locked"); return }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first else {
            updateStatus("Waiting for Notification Center"); return
        }
        if app.isActive {
            arrivals = BannerArrivals()
            updateStatus("Paused while Notification Center is open")
            return
        }
        let screens = NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDisplayBounds($0.uint32Value) }
        }
        let pid = app.processIdentifier
        let visible = await Task.detached(priority: .utility) { NotificationBannerReader.visible(pid: pid, screens: screens) }.value
        guard !Task.isCancelled, enabled, hasAccess, NotificationBannerReader.sessionVisible else { return }
        guard let visible else { updateStatus("Waiting for Notification Center"); return }
        updateStatus("Listening for visible banners")
        for text in arrivals.update(visible) {
            let runningID = NSWorkspace.shared.runningApplications.first { $0.localizedName?.caseInsensitiveCompare(text.appName) == .orderedSame }?.bundleIdentifier
            let notice = AppNotice(appName: text.appName, title: text.title, body: text.body, receivedAt: Date(), bundleIdentifier: text.bundleIdentifier ?? runningID)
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
