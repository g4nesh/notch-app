import AppKit
import ServiceManagement

@MainActor
final class TurnbellDelegate: NSObject, NSApplicationDelegate {
    private let defaults = UserDefaults.standard
    private var item: NSStatusItem!
    private var monitor: InboxMonitor?
    private var activityMonitor: ActivityMonitor?
    private var history: [CompletionEvent] = []
    private var active: [ActivitySession] = []
    private var waiting: [CompletionEvent] = []
    private var dismissal: DispatchWorkItem?
    private var visible: Display = .hidden
    private let connections = ConnectionsController()
    private lazy var panel = NotchPanelController(
        onDismiss: { [weak self] in self?.dismiss() },
        onShowActivity: { [weak self] pinned in self?.showActivity(pinned: pinned) },
        onSettings: { [weak self] in self?.showConnections() })

    private enum Display { case hidden, completion, activity }
    private var paused: Bool { defaults.bool(forKey: "pauseReminders") }
    private var enabled: Bool { !defaults.bool(forKey: "notchDisabled") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        configureAppMenu()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(menuBarPressed(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        refreshIcon()
        panel.setEnabled(enabled)
        monitor = InboxMonitor(store: .applicationStore) { [weak self] result, initial in
            DispatchQueue.main.async { self?.received(result, initial: initial) }
        }
        monitor?.start()
        activityMonitor = ActivityMonitor(store: .applicationStore) { [weak self] sessions in
            DispatchQueue.main.async {
                guard let self else { return }
                self.connections.acknowledgeActivity(sessions)
                self.active = sessions.filter { !isLocalCheckSession($0.sessionID) }
                self.panel.updateActivities(self.active)
                self.syncDiagnostics()
            }
        }
        activityMonitor?.start()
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
        if !checkOnLaunch, launchReason?.enumCodeValue != keyAELaunchedAsLogInItem,
                  !CommandLine.arguments.contains("--background") {
            openNotch()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openNotch()
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { controls() }

    private func received(_ result: ImportResult, initial: Bool) {
        history = result.history
        syncDiagnostics()
        connections.acknowledge(result.checks)
        if visible == .activity {
            panel.updateHistory(history)
        } else if !initial && enabled && !paused {
            let cutoff = Date().addingTimeInterval(-90)
            waiting.append(contentsOf: result.arrivals.filter { $0.finishedAt >= cutoff })
            showNext()
        }
    }

    private func showNext() {
        guard visible == .hidden, enabled, !waiting.isEmpty else { return }
        present(waiting.removeFirst())
    }

    private func present(_ event: CompletionEvent) {
        dismissal?.cancel()
        visible = .completion
        panel.showCompletion(event)
        scheduleDismissal(after: 6)
    }

    private func scheduleDismissal(after seconds: TimeInterval) {
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.visible == .completion else { return }
            if self.panel.isReadingCompletion { self.scheduleDismissal(after: 1) }
            else { self.dismiss() }
        }
        dismissal = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timer)
    }

    private func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        visible = .hidden
        if waiting.isEmpty { panel.hide() } else { showNext() }
    }

    private func showActivity(pinned: Bool) {
        guard enabled else { return }
        dismissal?.cancel()
        dismissal = nil
        waiting.removeAll()
        visible = .activity
        panel.showHistory(history, pinned: pinned)
        syncDiagnostics()
    }

    @objc private func openNotch() {
        if !enabled { setEnabled(true) }
        showActivity(pinned: true)
    }

    private func syncDiagnostics() {
        connections.update(history: history, active: active, lastHover: panel.lastHoverOpenedAt, enabled: enabled)
    }

    @objc private func showConnections() {
        dismiss()
        syncDiagnostics()
        connections.show { [weak self] source in
            guard let self else { return }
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
            waiting.removeAll()
            dismiss()
        }
        panel.setEnabled(value)
        refreshIcon()
        syncDiagnostics()
    }

    @objc private func toggleEnabled() { setEnabled(!enabled) }

    @objc private func togglePause() {
        defaults.set(!paused, forKey: "pauseReminders")
        if paused {
            waiting.removeAll()
            if visible == .completion { dismiss() }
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
        entry("Pause finish reminders", #selector(togglePause)).state = paused ? .on : .off
        let login = SMAppService.mainApp.status
        entry(login == .requiresApproval ? "Approve Open at Login…" : "Open at Login",
              #selector(toggleLogin)).state = login == .enabled ? .on : .off
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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
        options.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.submenu = options
        NSApp.mainMenu = menu
    }
}

@main
enum TurnbellApp {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = TurnbellDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
