import AppKit
import ServiceManagement
import os

@MainActor
final class TurnbellDelegate: NSObject, NSApplicationDelegate {
    private let defaults = UserDefaults.standard
    private var item: NSStatusItem!
    private var monitor: InboxMonitor?
    private var activityMonitor: ActivityMonitor?
    private var codexMonitor: CodexSessionMonitor?
    private var codexGeneration = 0
    private var codexActive: [ActivitySession] = []
    private var hookActive: [ActivitySession] = []
    private var codexEnabled: Bool { !defaults.bool(forKey: "codexLocalTrackingDisabled") }
    private var history: [CompletionEvent] = []
    private var active: [ActivitySession] = []
    private var waiting: [CompletionEvent] = []
    private var appQueue: [DesktopReminder] = []
    private var displayedApp: DesktopReminder?
    private var dismissal: DispatchWorkItem?
    private var lifecycle: WorkspaceLifecycle?
    private let log = Logger(subsystem: "com.g4nesh.Turnbell", category: "Workspace")
    private var visible: Display = .hidden
    private let connections = ConnectionsController()
    private lazy var panel = NotchPanelController(
        onDismiss: { [weak self] in self?.dismiss(clearQueue: true) },
        onShowActivity: { [weak self] fullHeight in self?.showActivity(fullHeight: fullHeight) },
        onSettings: { [weak self] in self?.showConnections() })

    private enum Display { case hidden, completion, appReminder, activity }
    private var paused: Bool { defaults.bool(forKey: "pauseReminders") }
    private var enabled: Bool { !defaults.bool(forKey: "notchDisabled") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureAppMenu()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(menuBarPressed(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        refreshIcon()
        lifecycle = WorkspaceLifecycle(center: NSWorkspace.shared.notificationCenter) { [weak self] suspended in
            self?.workspaceChanged(suspended: suspended)
        }
        panel.setEnabled(enabled)
        monitor = InboxMonitor(store: .applicationStore) { [weak self] result, initial in
            DispatchQueue.main.async { self?.received(result, initial: initial) }
        }
        monitor?.start()
        activityMonitor = ActivityMonitor(store: .applicationStore) { [weak self] sessions in
            DispatchQueue.main.async {
                guard let self else { return }
                self.connections.acknowledgeActivity(sessions)
                self.hookActive = sessions.filter { !isLocalCheckSession($0.sessionID) }
                self.updateActivities()
            }
        }
        activityMonitor?.start()
        connections.onCodexConnection = { [weak self] enabled in
            guard let self else { return }
            self.defaults.set(!enabled, forKey: "codexLocalTrackingDisabled")
            self.configureCodex()
        }
        configureCodex()
        DesktopApps.notices.onNotice = { [weak self] in self?.receive(.notice($0)) }
        DesktopApps.notices.onClear = { [weak self] in self?.clearAppReminders(notices: true) }
        CalendarIntegration.shared.onReminder = { [weak self] in self?.receive(.calendar($0)) }
        CalendarIntegration.shared.onClear = { [weak self] in self?.clearAppReminders(notices: false) }
        if enabled { DesktopApps.notices.start() }
        CalendarIntegration.shared.start()
        ChromeYouTubeSetup.shared.restore()
        ResponsivenessProbe.startIfRequested()
        // Login launches stay quiet. A deliberate launch opens the panel immediately.
        let launchReason = NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: keyAEPropData)
        let checkOnLaunch = CommandLine.arguments.contains("--check")
        Task {
            await Task.detached(priority: .utility) {
                if FileManager.default.fileExists(atPath: HookDiagnostics.installedHelper.path) {
                    _ = try? HookDiagnostics.runHelper(HookDiagnostics.bundledHelper, "update-helper")
                }
            }.value
            if checkOnLaunch { runCheck() }
        }
        if CommandLine.arguments.contains("--connect-youtube") {
            ChromeYouTubeSetup.shared.prepare()
            showConnections()
        } else if CommandLine.arguments.contains("--connect-apps") {
            showConnections()
            CalendarIntegration.shared.connect { DesktopApps.notices.connect() }
        } else if CommandLine.arguments.contains("--connections") {
            showConnections()
        } else if CommandLine.arguments.contains("--connect-spotify") {
            if !enabled { setEnabled(true) }
            panel.openSound()
            MediaController.shared.connect(.spotify)
        } else if !checkOnLaunch, launchReason?.enumCodeValue != keyAELaunchedAsLogInItem,
                  !CommandLine.arguments.contains("--background") {
            openNotch()
        }
    }

    private func workspaceChanged(suspended: Bool) {
        if suspended {
            dismissal?.cancel()
            dismissal = nil
            waiting.removeAll()
            appQueue.removeAll()
            displayedApp = nil
            visible = .hidden
            panel.suspend()
            MediaController.shared.suspend()
            SystemAudio.shared.suspend()
            DesktopApps.notices.suspend()
            CalendarIntegration.shared.suspend()
            log.info("Suspended for display, session or system sleep")
        } else {
            SystemAudio.shared.resume()
            MediaController.shared.resume()
            CalendarIntegration.shared.resume()
            DesktopApps.notices.resume()
            panel.resume()
            monitor?.rescan()
            activityMonitor?.start()
            codexMonitor?.rescan()
            log.info("Resumed workspace and requested fresh device, display and session state")
        }
    }

    private func configureCodex() {
        codexGeneration += 1
        let generation = codexGeneration
        codexMonitor?.stop()
        codexMonitor = nil
        codexActive = []
        connections.codexStatus(enabled: codexEnabled, available: nil)
        updateActivities()
        guard codexEnabled else { return }
        let reader = CodexSessionMonitor { [weak self] update in
            DispatchQueue.main.async {
                guard let self, self.codexGeneration == generation else { return }
                self.connections.codexStatus(enabled: true, available: update.available)
                self.codexActive = update.active
                self.monitor?.ingest(update.completions, historical: update.historicalIDs)
                self.updateActivities()
            }
        }
        codexMonitor = reader
        reader.start()
    }

    private func updateActivities() {
        var sessions = [String: ActivitySession]()
        for turn in hookActive + codexActive {
            guard turn.source != .codex || codexEnabled else { continue }
            let key = turn.source.rawValue + "/" + turn.sessionID.lowercased()
            let signal = turn.updatedAt ?? turn.startedAt
            if let last = history.first(where: {
                $0.source == turn.source && $0.sessionID?.lowercased() == turn.sessionID.lowercased()
            }), last.finishedAt >= signal { continue }
            if let other = sessions[key], other.updatedAt ?? other.startedAt > signal { continue }
            sessions[key] = turn
        }
        let next = sessions.values.sorted { ($0.startedAt, $0.id.uuidString) > ($1.startedAt, $1.id.uuidString) }
        if active != next {
            active = next
            panel.updateActivities(next)
        }
        syncDiagnostics()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openNotch()
        return false
    }

    private func received(_ result: ImportResult, initial: Bool) {
        history = result.history
        updateActivities()
        connections.acknowledge(result.checks)
        if visible == .activity {
            panel.updateHistory(history)
        } else if !initial && enabled && !paused && lifecycle?.isSuspended != true {
            let cutoff = Date().addingTimeInterval(-90)
            waiting.append(contentsOf: result.arrivals.filter { $0.finishedAt >= cutoff && ($0.source != .codex || codexEnabled) })
            showNext()
        }
    }

    private func showNext() {
        guard visible == .hidden, enabled, !paused, lifecycle?.isSuspended != true else { return }
        if !waiting.isEmpty {
            present(waiting.removeFirst())
            return
        }
        appQueue.removeAll { $0.validUntil <= Date() }
        guard !appQueue.isEmpty else { return }
        let next = appQueue.removeFirst()
        displayedApp = next
        visible = .appReminder
        panel.showAppReminder(next)
        scheduleDismissal(after: 5)
    }

    private func receive(_ reminder: DesktopReminder) {
        guard enabled, !paused, lifecycle?.isSuspended != true, visible != .activity, reminder.validUntil > Date() else { return }
        appQueue.removeAll { $0.id == reminder.id || $0.validUntil <= Date() }
        appQueue.append(reminder)
        if appQueue.count > 4 { appQueue.removeFirst(appQueue.count - 4) }
        showNext()
    }

    private func clearAppReminders(notices: Bool) {
        func matches(_ reminder: DesktopReminder) -> Bool {
            switch reminder {
            case .notice: return notices
            case .calendar: return !notices
            }
        }
        appQueue.removeAll(where: matches)
        if let displayedApp, matches(displayedApp) { dismiss() }
    }

    private func present(_ event: CompletionEvent) {
        guard enabled, lifecycle?.isSuspended != true else { return }
        dismissal?.cancel()
        visible = .completion
        panel.showCompletion(event)
        scheduleDismissal(after: 6)
    }

    private func scheduleDismissal(after seconds: TimeInterval) {
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.visible == .completion || self.visible == .appReminder else { return }
            if self.panel.isReadingReminder { self.scheduleDismissal(after: 1) }
            else { self.dismiss() }
        }
        dismissal = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timer)
    }

    private func dismiss(clearQueue: Bool = false) {
        dismissal?.cancel()
        dismissal = nil
        visible = .hidden
        displayedApp = nil
        if clearQueue {
            waiting.removeAll()
            appQueue.removeAll()
        }
        panel.hide()
        showNext()
    }

    private func showActivity(fullHeight: Bool) {
        guard enabled, lifecycle?.isSuspended != true else { return }
        dismissal?.cancel()
        dismissal = nil
        waiting.removeAll()
        appQueue.removeAll()
        displayedApp = nil
        visible = .activity
        panel.showHistory(history, fullHeight: fullHeight)
        syncDiagnostics()
    }

    @objc private func openNotch() {
        lifecycle?.userDidOpen()
        if !enabled { setEnabled(true) }
        showActivity(fullHeight: true)
    }

    private func syncDiagnostics() {
        connections.update(history: history, active: active, lastHover: panel.lastHoverOpenedAt, enabled: enabled)
    }

    @objc private func showConnections() {
        dismiss(clearQueue: true)
        syncDiagnostics()
        connections.show { [weak self] source in
            guard let self, self.lifecycle?.isSuspended != true else { return }
            if !self.enabled { self.setEnabled(true) }
            self.present(.preview(source))
        }
    }

    @objc private func runCheck() {
        showConnections()
        connections.runCheck()
    }

    private func setEnabled(_ value: Bool) {
        defaults.set(!value, forKey: "notchDisabled")
        if !value {
            dismiss(clearQueue: true)
        }
        panel.setEnabled(value)
        if value { DesktopApps.notices.start() } else { DesktopApps.notices.stop() }
        refreshIcon()
        syncDiagnostics()
    }

    @objc private func toggleEnabled() { setEnabled(!enabled) }

    @objc private func togglePause() {
        defaults.set(!paused, forKey: "pauseReminders")
        if paused {
            waiting.removeAll()
            appQueue.removeAll()
            if visible == .completion || visible == .appReminder { dismiss() }
        }
    }

    @objc private func toggleLogin() {
        do {
            let service = SMAppService.mainApp
            if service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            } else if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn’t change Open at Login"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private func refreshIcon() {
        let image = NSImage(size: NSSize(width: 20, height: 16), flipped: true) { _ in
            let path = NSBezierPath(roundedRect: NSRect(x: 1, y: 2.5, width: 18, height: 11.5),
                                    xRadius: 3, yRadius: 3)
            NSColor.labelColor.setStroke()
            path.lineWidth = 1.5
            path.stroke()
            let camera = NSBezierPath(roundedRect: NSRect(x: 6.5, y: 2, width: 7, height: 4),
                                      xRadius: 1.6, yRadius: 1.6)
            NSColor.labelColor.setFill()
            camera.fill()
            return true
        }
        image.isTemplate = true
        item.button?.image = image
        item.button?.alphaValue = enabled ? 1 : 0.55
        item.button?.toolTip = "Open notch · Right-click for controls"
        item.button?.setAccessibilityLabel("Open notch")
    }

    @objc private func menuBarPressed(_ button: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            controls().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 3), in: button)
        } else {
            openNotch()
        }
    }

    private func controls() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func entry(_ title: String, _ action: Selector) -> NSMenuItem {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
            return entry
        }
        _ = entry("Open notch", #selector(openNotch))
        _ = entry("Settings & diagnostics…", #selector(showConnections))
        _ = entry("Run local check", #selector(runCheck))
        menu.addItem(.separator())
        entry("Enable notch", #selector(toggleEnabled)).state = enabled ? .on : .off
        entry("Pause notch reminders", #selector(togglePause)).state = paused ? .on : .off
        let login = SMAppService.mainApp.status
        entry(login == .requiresApproval ? "Approve Open at Login…" : "Open at Login",
              #selector(toggleLogin)).state = login == .enabled ? .on : .off
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Quit Notch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        return menu
    }

    private func configureAppMenu() {
        let menu = NSMenu()
        let main = NSMenuItem()
        menu.addItem(main)
        let options = NSMenu()
        let open = options.addItem(withTitle: "Open notch", action: #selector(openNotch), keyEquivalent: "o")
        open.target = self
        let settings = options.addItem(withTitle: "Settings & diagnostics…", action: #selector(showConnections),
                                       keyEquivalent: ",")
        settings.target = self
        let check = options.addItem(withTitle: "Run local check", action: #selector(runCheck), keyEquivalent: "")
        check.target = self
        options.addItem(.separator())
        options.addItem(withTitle: "Quit Notch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.submenu = options
        NSApp.mainMenu = menu
    }
}

@main
enum TurnbellApp {
    @MainActor static func main() {
        let application = NSApplication.shared
        // Match the bundle's LSUIElement policy when running the SwiftPM executable directly.
        application.setActivationPolicy(.accessory)
        let delegate = TurnbellDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
