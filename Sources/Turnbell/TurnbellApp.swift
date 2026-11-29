import AppKit
import ServiceManagement

@MainActor
final class TurnbellDelegate: NSObject, NSApplicationDelegate {
    private let defaults = UserDefaults.standard
    private var item: NSStatusItem!
    private var monitor: InboxMonitor?
    private var history: [CompletionEvent] = []
    private var waiting: [CompletionEvent] = []
    private var dismissal: DispatchWorkItem?
    private var visible: Display = .hidden
    private let connections = ConnectionsController()
    private lazy var panel = NotchPanelController(onDismiss: { [weak self] in self?.dismiss() },
                                                  onShowHistory: { [weak self] in self?.showHistory() })

    private enum Display { case hidden, completion, history }
    private var paused: Bool { defaults.bool(forKey: "pauseReminders") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        rebuildMenu()
        monitor = InboxMonitor(store: .applicationStore) { [weak self] result, initial in
            DispatchQueue.main.async { self?.received(result, initial: initial) }
        }
        monitor?.start()
        if !defaults.bool(forKey: "didWelcome") {
            defaults.set(true, forKey: "didWelcome")
            showConnections()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showConnections()
        return true
    }

    private func received(_ result: ImportResult, initial: Bool) {
        history = result.history
        if visible == .history {
            panel.updateHistory(history)
        } else if !initial && !paused {
            let cutoff = Date().addingTimeInterval(-90)
            waiting.append(contentsOf: result.arrivals.filter { $0.finishedAt >= cutoff })
            showNext()
        }
    }

    private func showNext() {
        guard visible == .hidden, !waiting.isEmpty else { return }
        present(waiting.removeFirst())
    }

    private func present(_ event: CompletionEvent) {
        dismissal?.cancel()
        visible = .completion
        panel.showCompletion(event)
        let timer = DispatchWorkItem { [weak self] in self?.dismiss() }
        dismissal = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: timer)
    }

    private func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        visible = .hidden
        if waiting.isEmpty { panel.hide() } else { showNext() }
    }

    @objc private func showHistory() {
        dismissal?.cancel()
        waiting.removeAll()
        visible = .history
        panel.showHistory(history)
    }

    @objc private func showConnections() {
        connections.show { [weak self] in self?.present(.preview($0)) }
    }

    @objc private func preview(_ sender: NSMenuItem) {
        present(.preview(sender.tag == 0 ? .codex : .claude))
    }

    @objc private func togglePause() {
        defaults.set(!paused, forKey: "pauseReminders")
        if paused {
            waiting.removeAll()
            if visible == .completion { dismiss() }
        }
        rebuildMenu()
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
        rebuildMenu()
    }

    private func rebuildMenu() {
        let image = NSImage(systemSymbolName: paused ? "bell.slash" : "bell.badge",
                            accessibilityDescription: "Turnbell")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = paused ? "Turnbell · Reminders paused" : "Turnbell"
        let menu = NSMenu()
        menu.autoenablesItems = false
        func entry(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
            entry.target = self
            menu.addItem(entry)
            return entry
        }
        _ = entry("Recent turns", #selector(showHistory))
        _ = entry("Connections…", #selector(showConnections))
        let previews = NSMenu()
        for (index, source) in AgentSource.allCases.enumerated() {
            let option = NSMenuItem(title: source.displayName, action: #selector(preview(_:)), keyEquivalent: "")
            option.target = self
            option.tag = index
            previews.addItem(option)
        }
        let previewItem = NSMenuItem(title: "Preview reminder", action: nil, keyEquivalent: "")
        previewItem.submenu = previews
        menu.addItem(previewItem)
        menu.addItem(.separator())
        entry("Pause reminders", #selector(togglePause)).state = paused ? .on : .off
        let loginStatus = SMAppService.mainApp.status
        entry(loginStatus == .requiresApproval ? "Approve Open at Login…" : "Open at Login",
              #selector(toggleLogin)).state = loginStatus == .enabled ? .on : .off
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Quit Turnbell", action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q")
        quit.target = NSApp
        item.menu = menu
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
