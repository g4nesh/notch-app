import AppKit
import QuartzCore
import SwiftUI

enum NotchPage { case activity, shelf }
enum NotchContent {
    case idle, completion(CompletionEvent), activity

    var expanded: Bool { if case .activity = self { return true }; return false }
}

// Cutout geometry adapted from Kai Azim's DynamicNotchKit (MIT).
extension NSScreen {
    var cameraHousing: CGRect? {
        guard let left = auxiliaryTopLeftArea, let right = auxiliaryTopRightArea else { return nil }
        let width = frame.width - left.width - right.width
        let height = max(safeAreaInsets.top, left.height, right.height)
        guard width > 0, height > 0 else { return nil }
        return CGRect(x: frame.minX + left.width, y: frame.maxY - height, width: width, height: height)
    }
}

struct NotchLayout {
    let frame: CGRect
    let cameraWidth: CGFloat
    let headerHeight: CGFloat
    let attached: Bool

    init(screen: NSScreen, content: NotchContent, page: NotchPage, active: Int, recent: Int) {
        let camera = screen.cameraHousing
        attached = camera != nil
        cameraWidth = camera?.width ?? 0
        headerHeight = max(29, camera?.height ?? 0)
        let width, height: CGFloat
        switch content {
        case .idle:
            width = camera.map { $0.width + 36 } ?? 58
            height = camera.map { $0.height + 4 } ?? 13
        case .completion:
            width = max(310, cameraWidth + 211)
            height = headerHeight + 43
        case .activity:
            width = max(390, cameraWidth + 218)
            let rows: CGFloat
            if page == .shelf {
                rows = 176
            } else {
                let running = active == 0 ? 57 : 21 + CGFloat(active) * 47
                let completed = recent == 0 ? 0 : 27 + CGFloat(recent) * 40
                rows = min(240, running + completed)
            }
            height = min(screen.visibleFrame.height - 12, headerHeight + 41 + rows + 13)
        }
        let w = min(screen.frame.width, width)
        let top = camera == nil ? screen.visibleFrame.maxY - 4 : screen.frame.maxY
        frame = CGRect(x: round((camera?.midX ?? screen.frame.midX) - w / 2),
                       y: top - height, width: w, height: height)
    }
}

/// Dwell on entry and a longer grace on exit let people cross the camera and reach a control.
struct NotchHover {
    enum Action { case show, close }
    var since: TimeInterval?
    var outsideSince: TimeInterval?
    var requiresExit = false

    mutating func action(inside: Bool, expanded: Bool, pinned: Bool, at now: TimeInterval) -> Action? {
        if !inside { requiresExit = false }
        if expanded {
            since = nil
            guard !pinned, !inside else { outsideSince = nil; return nil }
            if let start = outsideSince {
                if now - start >= 0.38 { outsideSince = nil; return .close }
            } else { outsideSince = now }
        } else {
            outsideSince = nil
            guard inside, !requiresExit else { since = nil; return nil }
            if let start = since {
                if now - start >= 0.14 { since = nil; return .show }
            } else { since = now }
        }
        return nil
    }
}

private final class NotchWindow: NSPanel {
    var pinned = false
    var dismiss: (() -> Void)?
    override var canBecomeKey: Bool { pinned }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func cancelOperation(_ sender: Any?) { dismiss?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { dismiss?() } else { super.keyDown(with: event) }
    }
}

private final class NotchHost: NSHostingView<NotchSurface> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class NotchPanelController: NSObject {
    private let panel: NotchWindow
    private var host: NotchHost?
    private var content = NotchContent.idle
    private var page = NotchPage.activity
    private var pinned = false
    private var hover = NotchHover()
    private var history: [CompletionEvent] = []
    private var activities: [ActivitySession] = []
    private var hoverTimer: Timer?
    private var displays: [NSScreen] = []
    private var preferredScreen: NSScreen?
    private let onDismiss: () -> Void
    private let onShowActivity: (Bool) -> Void
    private let onSettings: () -> Void
    private(set) var isHoverEnabled = false
    private(set) var lastHoverOpenedAt: Date?

    init(onDismiss: @escaping () -> Void, onShowActivity: @escaping (Bool) -> Void,
         onSettings: @escaping () -> Void) {
        self.onDismiss = onDismiss
        self.onShowActivity = onShowActivity
        self.onSettings = onSettings
        panel = NotchWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        super.init()
        panel.title = "Agent activity"
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.dismiss = onDismiss
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        screensChanged()
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isHoverEnabled else { return }
        isHoverEnabled = enabled
        hover = NotchHover()
        hoverTimer?.invalidate()
        hoverTimer = nil
        guard enabled else {
            content = .idle
            pinned = false
            panel.orderOut(nil)
            return
        }
        refresh()
        // Reading the pointer position works across apps and Spaces without an event tap
        // or Accessibility permission, including points inside the physical camera cutout.
        let timer = Timer(timeInterval: 0.10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.samplePointer() }
        }
        timer.tolerance = 0.025
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    func showCompletion(_ event: CompletionEvent) {
        guard isHoverEnabled else { return }
        content = .completion(event)
        pinned = false
        hover = NotchHover()
        refresh(animate: true)
    }

    func showHistory(_ events: [CompletionEvent], pinned: Bool = true) {
        guard isHoverEnabled else { return }
        history = events
        let entering = !content.expanded
        if entering { page = .activity }
        content = .activity
        self.pinned = pinned
        hover = NotchHover()
        refresh(animate: entering)
    }

    func updateHistory(_ events: [CompletionEvent]) {
        history = events
        if content.expanded { refresh() }
    }

    func updateActivities(_ sessions: [ActivitySession]) {
        guard activities != sessions else { return }
        activities = sessions
        if isHoverEnabled { refresh() }
    }

    func hide() {
        content = .idle
        pinned = false
        page = .activity
        hover = NotchHover()
        refresh()
        hover.requiresExit = activationFrame().contains(NSEvent.mouseLocation)
    }

    @objc private func screensChanged() {
        displays = NSScreen.screens
        preferredScreen = displays.first { $0.cameraHousing != nil }
        refresh()
    }

    private func screen(at point: CGPoint) -> NSScreen? {
        preferredScreen ?? displays.first { $0.frame.contains(point) } ?? displays.first
    }

    private func activationFrame() -> CGRect {
        let padded = panel.frame.insetBy(dx: -3, dy: content.expanded ? -7 : -4)
        // For an unnotched display the small handle sits below the menu bar. Include
        // the vertical corridor up to the top edge so hovering top-center still works.
        guard preferredScreen == nil, let screen = panel.screen else { return padded }
        return CGRect(x: padded.minX, y: padded.minY, width: padded.width,
                      height: screen.frame.maxY - padded.minY + 2)
    }

    private func samplePointer() {
        let point = NSEvent.mouseLocation
        if preferredScreen == nil, !content.expanded, let screen = screen(at: point), panel.screen != screen {
            refresh()
        }
        let inside = activationFrame().contains(point)
        let action = hover.action(inside: inside, expanded: content.expanded, pinned: pinned,
                                  at: ProcessInfo.processInfo.systemUptime)
        switch action {
        case .show:
            lastHoverOpenedAt = Date()
            onShowActivity(false)
        case .close: onDismiss()
        case nil: break
        }
    }

    private func select(_ next: NotchPage) {
        page = next
        refresh()
    }

    private func togglePin() {
        pinned.toggle()
        hover = NotchHover()
        refresh()
    }

    private func refresh(animate: Bool = false) {
        guard isHoverEnabled, let chosen = screen(at: NSEvent.mouseLocation) else {
            panel.orderOut(nil)
            return
        }
        let layout = NotchLayout(screen: chosen, content: content, page: page,
                                 active: activities.count, recent: history.count)
        let surface = NotchSurface(content: content, layout: layout, page: page, pinned: pinned,
            activities: activities, history: history, select: { [weak self] in self?.select($0) },
            togglePin: { [weak self] in self?.togglePin() }, dismiss: onDismiss,
            open: { [weak self] in self?.onShowActivity(true) }, settings: onSettings,
            openShelf: { [weak self] in
                guard let self else { return }
                if !self.content.expanded { self.onShowActivity(false) }
                if self.page != .shelf { self.select(.shelf) }
            })
        panel.pinned = content.expanded && pinned
        if let host {
            host.rootView = surface
        } else {
            let new = NotchHost(rootView: surface)
            new.sizingOptions = []
            new.wantsLayer = true
            panel.contentView = new
            host = new
        }
        panel.setFrame(layout.frame, display: true)
        if !panel.isVisible { panel.orderFrontRegardless() }
        if animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.60
            fade.toValue = 1
            fade.duration = 0.16
            host?.layer?.add(fade, forKey: "reveal")
        }
    }

    deinit { hoverTimer?.invalidate() }
}
