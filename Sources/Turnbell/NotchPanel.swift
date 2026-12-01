import AppKit
import Combine
import QuartzCore
import SwiftUI

enum NotchPage: Hashable { case activity, sound, shelf, apps }
enum NotchContent {
    case idle, completion(CompletionEvent), appReminder(DesktopReminder), activity, conversation(CompletionEvent)

    var expanded: Bool {
        switch self {
        case .activity, .conversation: return true
        case .idle, .completion, .appReminder: return false
        }
    }

    var isReminder: Bool {
        switch self {
        case .completion, .appReminder: return true
        default: return false
        }
    }

    var transitionID: String {
        switch self {
        case .idle: return "idle"
        case .completion(let event): return "completed-" + event.id.uuidString
        case .appReminder(let reminder): return "app-" + reminder.id
        case .activity: return "activity"
        case .conversation(let event): return "reply-" + event.id.uuidString
        }
    }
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

@MainActor protocol NotchDisplayGeometry {
    var frame: CGRect { get }
    var visibleFrame: CGRect { get }
    var cameraHousing: CGRect? { get }
}

extension NSScreen: NotchDisplayGeometry {}

struct NotchLayout {
    static let toolbarHeight: CGFloat = 26
    static let toolbarTop: CGFloat = 2
    static let bodyGap: CGFloat = 8
    static let contentInset: CGFloat = 12
    var horizontalInset: CGFloat { (attached ? NotchOutline.expandedEar : 0) + Self.contentInset }

    let frame: CGRect
    let cameraWidth: CGFloat
    let headerHeight: CGFloat
    let attached: Bool
    let belowMenuBar: Bool
    let tuckedUnderCamera: Bool
    let compact: CompactNotchMetrics

    func openingOpacity(at presentedWidth: CGFloat) -> Double {
        // Wait until the widening shell can actually contain the toolbar.
        let t = max(0, min(1, 1 - (frame.width - presentedWidth) / (2 * Self.contentInset)))
        return Double(t * t * (3 - 2 * t))
    }

    @MainActor init(screen: any NotchDisplayGeometry, content: NotchContent, page: NotchPage, active: Int, recent: Int,
                    hasPlayback: Bool = false, activeProviders: Int = 0, hoverPreview: Bool = false,
                    shelfCount: Int = 0, measuredBodyHeight: CGFloat? = nil,
                    wingSpace: CompactWingSpace = .unrestricted, menuBarHeight: CGFloat = 0,
                    canTuckUnderCamera: Bool = false) {
        let camera = screen.cameraHousing
        let physicalWidth = camera?.width ?? 0
        let hasIndicators = hasPlayback || activeProviders > 0
        let fitted = CompactNotchMetrics(height: camera?.height ?? 28, cameraWidth: physicalWidth,
                                         activeProviders: activeProviders, hasPlayback: hasPlayback,
                                         wingSpace: camera == nil ? .unrestricted : wingSpace)
        func surfaceWidth(camera width: CGFloat) -> CGFloat {
            switch content {
            case .idle: return hasIndicators ? fitted.width : (camera?.width ?? 58)
            case .completion: return max(310, width + 211)
            case .appReminder: return max(335, width + 211)
            case .conversation: return max(430, width + 230)
            case .activity: return max(390, width + 218)
            }
        }
        if case .idle = content {
            belowMenuBar = camera == nil || (hasIndicators && fitted.placements.isEmpty)
        } else if let camera {
            let wing = (surfaceWidth(camera: physicalWidth) - physicalWidth) / 2
            let left = min(wingSpace.leading, camera.minX - screen.visibleFrame.minX)
            let right = min(wingSpace.trailing, screen.visibleFrame.maxX - camera.maxX)
            belowMenuBar = wing > left || wing > right
        } else { belowMenuBar = true }
        attached = !belowMenuBar
        cameraWidth = attached ? physicalWidth : 0
        headerHeight = attached ? max(29, camera?.height ?? 0) : 29
        let tabHeight: CGFloat = 24
        var tab: CompactNotchMetrics?
        if belowMenuBar, case .idle = content, hasIndicators, canTuckUnderCamera, let camera {
            let row = CompactNotchMetrics(height: tabHeight, cameraWidth: 0, activeProviders: activeProviders,
                                          hasPlayback: hasPlayback)
            // Rounding the centered frame to device points must keep the whole tab inside the camera's projection.
            let x = round(camera.midX - row.width / 2)
            if row.width <= camera.width - 2, x >= screen.visibleFrame.minX,
               x + row.width <= screen.visibleFrame.maxX { tab = row }
        }
        tuckedUnderCamera = tab != nil
        if let tab { compact = tab }
        else if belowMenuBar, camera != nil {
            compact = CompactNotchMetrics(height: 28, cameraWidth: 0, activeProviders: activeProviders,
                                          hasPlayback: hasPlayback)
        } else { compact = fitted }

        let bounds = belowMenuBar ? screen.visibleFrame : screen.frame
        let menuHeight = max(menuBarHeight, NSStatusBar.system.thickness, camera?.height ?? 0)
        let top: CGFloat
        if tuckedUnderCamera, let camera { top = camera.minY }
        else if belowMenuBar { top = min(bounds.maxY, screen.frame.maxY - menuHeight) - 4 }
        else { top = screen.frame.maxY }
        let availableHeight = max(0, top - screen.visibleFrame.minY - 8)
        var center = camera?.midX ?? screen.frame.midX
        var width = surfaceWidth(camera: cameraWidth)
        let height: CGFloat
        switch content {
        case .idle:
            if tuckedUnderCamera { height = tabHeight }
            else if attached { height = camera?.height ?? headerHeight }
            else { height = hasIndicators ? 28 : 13 }
            width = hasIndicators ? compact.width : (attached ? physicalWidth : 58)
            if attached { center += (compact.trailingWidth - compact.leadingWidth) / 2 }
        case .completion(let event):
            height = headerHeight + (event.summary?.isEmpty == false ? 62 : 43)
        case .appReminder:
            height = headerHeight + 60
        case .conversation(let event):
            let contentWidth = min(bounds.width, width) - 44
            let text = (event.summary ?? "") as NSString
            let summaryHeight = text.boundingRect(with: CGSize(width: contentWidth, height: 150),
                options: [.usesLineFragmentOrigin], attributes: [.font: NSFont.systemFont(ofSize: 13)]).height
            let readingArea = min(135, max(70, ceil(summaryHeight) + 18))
            height = headerHeight + 105 + readingArea
        case .activity:
            let rows: CGFloat
            switch page {
            case .apps:
                rows = min(hoverPreview ? 154 : 186, measuredBodyHeight ?? 120)
            case .shelf:
                rows = ShelfLayout.height(count: shelfCount)
            case .sound:
                rows = measuredBodyHeight ?? 91
            case .activity:
                let running = active == 0 ? 54 : 21 + CGFloat(active) * 44 + CGFloat(active - 1) * 4
                let completed = recent == 0 ? 0 : 27 + CGFloat(recent) * 40
                // A glance can show the idle row, Recent heading and two results.
                // The scroll view still exposes every turn. Pinning gives it more room.
                rows = min(hoverPreview ? 164 : 240, running + completed)
            }
            let toolbar = Self.toolbarTop + Self.toolbarHeight + Self.bodyGap
            height = headerHeight + toolbar + rows + Self.contentInset
        }
        let w = min(bounds.width, width)
        let h = min(availableHeight, height)
        let x = min(max(round(center - w / 2), bounds.minX), bounds.maxX - w)
        frame = CGRect(x: x, y: top - h, width: w, height: h)
    }
}

/// Keep the native window's intermediate frames out of occupied menu-bar hit targets.
struct NotchMenuBand {
    let camera: CGRect
    let bottom: CGFloat
    let space: CompactWingSpace

    func constrain(_ proposed: CGRect, belowMenuBar: Bool, tucked: Bool) -> CGRect {
        var frame = proposed
        if tucked {
            // Raise the tab as both edges of the closing panel enter the camera's shadow.
            let inset = min(frame.minX - camera.minX, camera.maxX - frame.maxX)
            let progress = max(0, min(1, inset / 12))
            let top = bottom - 4 + (camera.minY - bottom + 4) * progress
            frame.origin.y = min(camera.minY, top) - frame.height
        } else if !belowMenuBar && frame.maxY > bottom {
            // A spring reversal or a newly arrived item can narrow either wing mid-frame.
            let left = max(frame.minX, camera.minX - space.leading)
            let right = min(frame.maxX, camera.maxX + space.trailing)
            frame.origin.x = left
            frame.size.width = max(1, right - left)
        }
        return frame
    }
}

/// Dwell on entry and a longer grace on exit let people cross the camera and reach a control.
struct NotchHover {
    enum Action { case show, close }
    var since: TimeInterval?
    var outsideSince: TimeInterval?
    var requiresExit = false
    var waitingForEntry = false

    static func activationFrame(for content: NotchContent, presented: CGRect, target: CGRect,
                                unnotchedScreenTop: CGFloat?) -> CGRect {
        // A collapsing panel should hand hover back to the compact notch immediately.
        let frame: CGRect
        if case .idle = content { frame = target } else { frame = presented }
        let padded = frame.insetBy(dx: -3, dy: content.expanded ? -7 : -4)
        guard let top = unnotchedScreenTop else { return padded }
        return CGRect(x: padded.minX, y: padded.minY, width: padded.width,
                      height: top - padded.minY + 2)
    }

    mutating func action(inside: Bool, expanded: Bool, at now: TimeInterval) -> Action? {
        if !inside { requiresExit = false }
        if expanded {
            since = nil
            if inside { waitingForEntry = false; outsideSince = nil; return nil }
            // A menu or Dock click may start far from the camera. Allow time to reach it.
            let grace = waitingForEntry ? 2.5 : 0.23
            if let start = outsideSince {
                if now - start >= grace { outsideSince = nil; return .close }
            } else { outsideSince = now }
        } else {
            outsideSince = nil
            guard inside, !requiresExit else { since = nil; return nil }
            if let start = since {
                if now - start >= 0.11 { since = nil; return .show }
            } else { since = now }
        }
        return nil
    }
}

private final class NotchWindow: NSPanel {
    var acceptsKeyboard = false
    var dismiss: (() -> Void)?
    override var canBecomeKey: Bool { acceptsKeyboard }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func cancelOperation(_ sender: Any?) { dismiss?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { dismiss?() } else { super.keyDown(with: event) }
    }
}

@MainActor
private final class NotchScene: ObservableObject {
    @Published var surface: NotchSurface
    init(_ surface: NotchSurface) { self.surface = surface }
}

private extension NotchSurface {
    var contentTransition: AnyTransition {
        if case .idle = content {
            // Wait for the shell to reach the camera before bringing the wings back.
            return .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.10).delay(0.18)),
                               removal: .opacity.animation(.easeOut(duration: 0.09)))
        }
        // Keep the outgoing controls readable as the bottom edge folds over them.
        return .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.055)),
                           removal: .opacity.animation(.easeIn(duration: 0.18).delay(0.025)))
    }
}

private struct NotchCanvas: View {
    @ObservedObject var scene: NotchScene
    let theme: NotchTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { area in
            let surface = scene.surface
            // The native silhouette reveals and clips the content at its actual size.
            surface
                .fixedSize()
                .opacity(surface.content.expanded && !reduceMotion
                    ? surface.layout.openingOpacity(at: area.size.width) : 1)
                .id(surface.content.transitionID)
                .transition(reduceMotion ? .identity : surface.contentTransition)
                .frame(width: area.size.width, height: area.size.height, alignment: .top)
        }
        .notchTheme(theme)
    }
}

/// The opaque fill and its mask resize together in the window compositor. Keeping
/// them outside the content transition also clips the outgoing text during a reversal.
private final class NotchContainer: NSView {
    private let host: NSView
    private let silhouette = CAShapeLayer()
    private let fill = CAGradientLayer()
    var attached = true
    var tucked = false
    var headerHeight = CGFloat(32)
    var compactCenterX: CGFloat?

    init(host: NSView) {
        self.host = host
        super.init(frame: .zero)
        wantsLayer = true
        layer?.mask = silhouette
        fill.colors = [NSColor.black.cgColor, NSColor.black.cgColor,
                       NSColor(srgbRed: 0.045, green: 0.052, blue: 0.056, alpha: 1).cgColor]
        fill.startPoint = CGPoint(x: 0.5, y: 1)
        fill.endPoint = CGPoint(x: 0.5, y: 0)
        layer?.addSublayer(fill)
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }
    required init?(coder: NSCoder) { nil }

    // A new provider can extend just the left edge. Keep the content at its final
    // screen coordinates while the window reveals it, clear of the physical camera.
    func alignCompactContent() {
        guard let window else { return }
        let offset = (compactCenterX ?? window.frame.midX) - window.frame.midX
        let origin = CGPoint(x: bounds.minX + offset, y: bounds.minY)
        if host.frame.origin != origin { host.setFrameOrigin(origin) }
    }

    func updateMask() {
        let travel = max(0, min(1, (bounds.height - headerHeight) / 140))
        let openness = travel * travel * (3 - 2 * travel)
        var shape = NotchOutline(attached: attached, expanded: false, tucked: tucked)
        shape.animatableData = .init(6 + (NotchOutline.expandedEar - 6) * openness, 14 + 6 * openness)
        let path = shape.path(in: bounds).cgPath
        // AppKit backing layers use a bottom-left origin. SwiftUI's notch shape
        // is defined from the top edge, where the camera cutout is anchored.
        var flip = CGAffineTransform(translationX: 0, y: bounds.height).scaledBy(x: 1, y: -1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        silhouette.frame = bounds
        silhouette.path = path.copy(using: &flip)
        fill.frame = bounds
        CATransaction.commit()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        updateMask()
    }
}

/// Ease the native hit window and its silhouette to the same exact endpoint.
/// Width unfolds slightly ahead of height, and height tucks away first on exit.
struct NotchResize {
    let from: CGSize
    let velocity: CGSize
    let target: CGSize
    let began: TimeInterval
    let opening: Bool
    var playbackOnly = false
    var fromCenterX: CGFloat = 0
    var centerVelocity: CGFloat = 0
    var targetCenterX: CGFloat = 0

    func sample(at time: TimeInterval) -> (size: CGSize, velocity: CGSize, centerX: CGFloat, centerVelocity: CGFloat, finished: Bool) {
        let elapsed = max(0, time - began)
        let width = abs(target.width - from.width), height = abs(target.height - from.height)
        let travel = min(1, max(width, height) / 220)
        let duration: CGFloat
        if playbackOnly {
            duration = opening ? 0.16 : 0.14
        } else {
            duration = opening ? 0.215 + 0.135 * travel : 0.180 + 0.105 * travel
        }

        func axis(_ start: CGFloat, _ speed: CGFloat, _ end: CGFloat,
                  leads: Bool) -> (position: CGFloat, speed: CGFloat, done: Bool) {
            let delta = end - start
            var span = duration * (leads ? 0.88 : 1)
            let movingTowardTarget = speed * delta > 0
            if movingTowardTarget {
                // A nearby new target can be reached sooner with the inherited velocity.
                span = min(span, 3 * abs(delta / speed))
            }
            if elapsed >= span || (delta == 0 && speed == 0) { return (end, 0, true) }
            let u = elapsed / span, remainder = 1 - u
            // Quintic smoothstep reaches rest with zero acceleration at both ends.
            let progress = u * u * u * (10 + u * (-15 + 6 * u))
            let rate = 30 * u * u * remainder * remainder / span

            // Carry the tangent across a retarget. Brake briefly on reversal so the
            // hit window follows the pointer without a jump or a long outward swing.
            let brake = movingTowardTarget ? span : min(span, 0.085)
            let v = min(1, elapsed / brake), fade = 1 - v
            let carried = speed * elapsed * fade * fade * fade
            let carriedRate = speed * fade * fade * (1 - 4 * v)
            return (start + delta * progress + carried, delta * rate + carriedRate, false)
        }
        let x = axis(from.width, velocity.width, target.width, leads: opening && height > 0)
        let y = axis(from.height, velocity.height, target.height, leads: !opening && width > 0)
        let center = axis(fromCenterX, centerVelocity, targetCenterX, leads: opening && height > 0)
        return (CGSize(width: x.position, height: y.position), CGSize(width: x.speed, height: y.speed),
                center.position, center.speed, x.done && y.done && center.done)
    }
}

private final class NotchHost: NSHostingView<NotchCanvas> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class NotchPanelController: NSObject {
    private let panel: NotchWindow
    private let theme: NotchTheme
    private var scene: NotchScene?
    private var container: NotchContainer?
    private var resize: NotchResize?
    private var targetFrame = CGRect.zero
    private var resizeTop: CGFloat = 0
    private var cameraBridge: CGRect?
    private var menuBand: NotchMenuBand?
    private var stopFrames: (() -> Void)?
    private let conversations: NotchConversationModel
    private let media: MediaController
    private let audio: SystemAudio
    private var audioChanges: AnyCancellable?
    private var compactPlayback: CompactPlayback?
    private var playbackActive: Bool { compactPlayback != nil }
    private var content = NotchContent.idle {
        didSet {
            if case .conversation = oldValue {
                if case .conversation = content { return }
                conversations.close()
            }
        }
    }
    private var page = NotchPage.activity
    private var measuredHeights: [NotchPage: CGFloat] = [:]
    private var fullHeight = false
    private var hover = NotchHover()
    private var history: [CompletionEvent] = []
    private var activities: [ActivitySession] = []
    private var activeProviders: [AgentSource] = []
    private var hoverTimer: Timer?
    private var previousPointer: CGPoint?
    private var displays: [NSScreen] = []
    private var preferredScreen: NSScreen?
    private let availableScreens: () -> [NSScreen]
    private let readMenuBar: (@Sendable (MenuBarOccupancy) -> MenuBarOccupancy.Measurement?)?
    private let menuQueue = DispatchQueue(label: "notch.menu-geometry", qos: .utility)
    private var menuMeasurement: MenuBarOccupancy.Measurement?
    private var menuOwnerObservation: NSKeyValueObservation?
    private var menuGeneration = 0
    private var menuReadPending = false
    private var nextMenuRead: TimeInterval = 0
    private var screenUpdatePending = false
    private var suspended = false
    private let onDismiss: () -> Void
    private let onShowActivity: (Bool) -> Void
    private let onSettings: () -> Void
    private(set) var isHoverEnabled = false
    private(set) var lastHoverOpenedAt: Date?

    var isReadingReminder: Bool {
        guard content.isReminder, panel.isVisible else { return false }
        return containsPointer(NSEvent.mouseLocation)
    }

    init(onDismiss: @escaping () -> Void, onShowActivity: @escaping (Bool) -> Void,
         onSettings: @escaping () -> Void, conversations: NotchConversationModel? = nil,
         media: MediaController? = nil, audio: SystemAudio? = nil,
         availableScreens: @escaping () -> [NSScreen] = { NSScreen.screens },
         theme: NotchTheme? = nil,
         readMenuBar: (@Sendable (MenuBarOccupancy) -> MenuBarOccupancy.Measurement?)? = { $0.read() }) {
        self.availableScreens = availableScreens
        self.readMenuBar = readMenuBar
        self.theme = theme ?? .shared
        self.conversations = conversations ?? NotchConversationModel()
        self.media = media ?? .shared
        self.audio = audio ?? .shared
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
        menuOwnerObservation = NSWorkspace.shared.observe(\.menuBarOwningApplication, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.menuOwnerChanged() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(menuOwnerChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        // Published changes are delivered before assignment. Read the settled pair of
        // player and system-output states on the next pass of the main queue.
        audioChanges = self.media.objectWillChange.merge(with: self.audio.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.updatePlayback() }
        updatePlayback()
    }

    private func updatePlayback() {
        let player = media.compactPlayer(outputPlayers: audio.outputPlayers)
        let playback: CompactPlayback?
        if player != nil || audio.hasOtherOutput {
            playback = .init(player: player, app: player == nil ? audio.outputApps.first : nil)
        } else {
            playback = nil
        }
        guard compactPlayback != playback else { return }
        compactPlayback = playback
        if case .idle = content, isHoverEnabled { refresh(compactChanged: true) }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isHoverEnabled else { return }
        isHoverEnabled = enabled
        if !enabled { withdraw(); return }
        if !suspended { reloadScreens() }
    }

    func suspend() {
        guard !suspended else { return }
        suspended = true
        withdraw()
    }

    func resume() {
        guard suspended else { return }
        suspended = false
        if isHoverEnabled { reloadScreens() }
    }

    private func withdraw() {
        cancelResize()
        invalidateMenuMeasurement()
        cameraBridge = nil
        menuBand = nil
        screenUpdatePending = false
        displays = []
        preferredScreen = nil
        targetFrame = .zero
        hover = NotchHover()
        previousPointer = nil
        hoverTimer?.invalidate()
        hoverTimer = nil
        content = .idle
        page = .activity
        fullHeight = false
        panel.acceptsKeyboard = false
        panel.orderOut(nil)
        panel.contentView = nil
        scene = nil
        container = nil
    }

    private func scheduleHoverSampling(responsive: Bool) {
        // Reading the pointer position works across apps and Spaces without an event tap
        // or Accessibility permission, including points inside the physical camera cutout.
        let interval: TimeInterval = displays.isEmpty ? 1 : (responsive ? 1.0 / 45 : 0.10)
        guard hoverTimer?.timeInterval != interval else { return }
        hoverTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.samplePointer() }
        }
        timer.tolerance = responsive ? 0.003 : 0.015
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    func showCompletion(_ event: CompletionEvent) { showReminder(.completion(event)) }

    func showAppReminder(_ reminder: DesktopReminder) { showReminder(.appReminder(reminder)) }

    private func showReminder(_ next: NotchContent) {
        guard isHoverEnabled, !suspended else { return }
        content = next
        page = .activity
        fullHeight = false
        hover = NotchHover(waitingForEntry: !containsPointer(NSEvent.mouseLocation))
        refresh()
    }

    func showHistory(_ events: [CompletionEvent], fullHeight: Bool = true) {
        guard isHoverEnabled, !suspended else { return }
        history = events
        conversations.update(history: events)
        content = .activity
        self.fullHeight = fullHeight
        hover = NotchHover(waitingForEntry: fullHeight && !containsPointer(NSEvent.mouseLocation))
        refresh()
    }

    func updateHistory(_ events: [CompletionEvent]) {
        history = events
        conversations.update(history: events)
        if content.expanded { refresh() }
    }

    func updateActivities(_ sessions: [ActivitySession]) {
        conversations.update(active: sessions)
        guard activities != sessions else { return }
        activities = sessions
        let providers = AgentSource.allCases.filter { source in sessions.contains { $0.source == source } }
        let marksChanged = providers != activeProviders
        activeProviders = providers
        if isHoverEnabled { refresh(compactChanged: marksChanged) }
    }

    func hide() {
        content = .idle
        fullHeight = false
        page = .activity
        hover = NotchHover()
        guard isHoverEnabled, !suspended, !displays.isEmpty else { return }
        refresh()
        hover.requiresExit = containsPointer(NSEvent.mouseLocation)
    }

    @objc private func screensChanged() {
        // AppKit can post several notifications as WindowServer rebuilds its display list.
        guard isHoverEnabled, !suspended, !screenUpdatePending else { return }
        screenUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.screenUpdatePending else { return }
            self.screenUpdatePending = false
            self.reloadScreens()
        }
    }

    private func reloadScreens() {
        cancelResize() // A reconnected screen needs a new display link, even at identical coordinates.
        invalidateMenuMeasurement()
        previousPointer = nil
        hover.since = nil
        hover.outsideSince = nil
        displays = availableScreens().filter { !$0.frame.isEmpty && $0.visibleFrame.height > 12 }
        preferredScreen = displays.first { $0.cameraHousing != nil }
        sampleMenuBar()
        refresh(placeImmediately: true)
        scheduleHoverSampling(responsive: false)
    }

    private func screen(at point: CGPoint) -> NSScreen? {
        preferredScreen ?? displays.first { $0.frame.contains(point) } ?? displays.first
    }

    private func activationFrame() -> CGRect {
        NotchHover.activationFrame(for: content, presented: panel.frame, target: targetFrame,
            unnotchedScreenTop: nil)
    }

    private var wingSpace: CompactWingSpace {
        menuMeasurement?.space ?? (readMenuBar == nil ? .unrestricted : .init(leading: 0, trailing: 0))
    }

    private func invalidateMenuMeasurement() {
        menuGeneration += 1
        menuMeasurement = nil
        nextMenuRead = 0
    }

    @objc private func menuOwnerChanged() {
        guard isHoverEnabled, !suspended, preferredScreen != nil, readMenuBar != nil else { return }
        invalidateMenuMeasurement()
        sampleMenuBar()
        refresh(compactChanged: true)
    }

    private func sampleMenuBar() {
        let now = ProcessInfo.processInfo.systemUptime
        guard let readMenuBar, !menuReadPending, now >= nextMenuRead,
              let screen = preferredScreen, let camera = screen.cameraHousing,
              let query = MenuBarOccupancy(display: screen, camera: camera) else { return }
        menuReadPending = true
        nextMenuRead = now + 0.45
        let generation = menuGeneration
        menuQueue.async { [weak self] in
            let result = readMenuBar(query)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.menuReadPending = false
                guard self.isHoverEnabled, !self.suspended else { return }
                guard generation == self.menuGeneration else { self.sampleMenuBar(); return }
                guard let display = self.preferredScreen, let camera = display.cameraHousing,
                      MenuBarOccupancy(display: display, camera: camera) == query else {
                    self.menuOwnerChanged()
                    return
                }
                guard self.menuMeasurement != result else { return }
                self.menuMeasurement = result
                self.refresh(compactChanged: true)
            }
        }
    }

    private func containsPointer(_ point: CGPoint) -> Bool {
        if let band = menuBand {
            if point.y >= band.bottom && point.y <= band.camera.maxY {
                guard point.x >= band.camera.minX - band.space.leading, point.x < band.camera.maxX + band.space.trailing else { return false }
                if scene?.surface.layout.belowMenuBar == true {
                    return cameraBridge?.contains(point) == true || (panel.frame.contains(point) && targetFrame.contains(point))
                }
            }
        } else if let screen = panel.screen,
                  point.y >= min(screen.visibleFrame.maxY, screen.frame.maxY - NSStatusBar.system.thickness) {
            return false
        }
        return activationFrame().contains(point) || cameraBridge?.contains(point) == true
    }

    private func samplePointer() {
        guard isHoverEnabled, !suspended else { return }
        // A wake notification can precede every usable display. Keep trying even if no second
        // screen notification arrives, and ignore the pointer until there is a real hit target.
        if displays.isEmpty { reloadScreens(); return }
        // If WindowServer stopped delivering display-link callbacks, release the old link and
        // finish the resize so the next click or hover can start a fresh animation.
        if let resize, resize.sample(at: CACurrentMediaTime()).finished { advanceFrame() }
        let point = NSEvent.mouseLocation
        if playbackActive || !activeProviders.isEmpty || content.expanded || content.isReminder ||
            activationFrame().insetBy(dx: -30, dy: -22).contains(point) {
            sampleMenuBar()
        }
        if preferredScreen == nil, !content.expanded, let screen = screen(at: point), panel.screen != screen {
            refresh()
        }
        // The completion itself opens its exact result. Keep that click target in
        // place while the pointer rests on it, including during the resize.
        let frame = activationFrame()
        let inside = containsPointer(point)
        if content.isReminder && hover.waitingForEntry && !inside {
            scheduleHoverSampling(responsive: false)
            return // Untouched reminders use the delegate’s display timeout.
        }
        let action = hover.action(inside: inside, expanded: content.expanded || content.isReminder,
                                  at: ProcessInfo.processInfo.systemUptime)
        let movingNearby = previousPointer != point && frame.insetBy(dx: -40, dy: -28).contains(point)
        previousPointer = point
        scheduleHoverSampling(responsive: movingNearby || hover.since != nil || (hover.outsideSince != nil && !hover.waitingForEntry))
        switch action {
        case .show:
            lastHoverOpenedAt = Date()
            let overSound = playbackActive && targetFrame.contains(point) &&
                scene?.surface.layout.compact.isSoundWing(point.x, in: targetFrame) == true
            page = overSound ? .sound : .activity
            onShowActivity(false)
        case .close: onDismiss()
        case nil: break
        }
    }

    private func showResult(_ event: CompletionEvent) {
        if !content.expanded { onShowActivity(true) } // Retire the reminder's dismissal timer.
        fullHeight = true
        hover = NotchHover()
        conversations.open(event)
        content = .conversation(event)
        refresh()
        panel.makeKey()
    }

    private func backToActivity() {
        content = .activity
        page = .activity
        refresh()
    }

    private func select(_ next: NotchPage) {
        if case .conversation = content { content = .activity }
        page = next
        refresh()
    }

    func openSound() {
        page = .sound
        onShowActivity(true)
    }

    private func toggleHeight() {
        fullHeight.toggle()
        refresh()
    }

    private func refresh(compactChanged: Bool = false, placeImmediately: Bool = false) {
        guard isHoverEnabled, !suspended else { return }
        guard let chosen = screen(at: NSEvent.mouseLocation) else {
            cancelResize()
            targetFrame = .zero
            panel.acceptsKeyboard = false
            panel.orderOut(nil)
            return
        }
        if playbackActive || !activeProviders.isEmpty || content.expanded || content.isReminder {
            // Menu extras can move while the bare camera is idle. Start from a safe layout
            // until the first fresh window-list snapshot arrives.
            if menuMeasurement != nil && ProcessInfo.processInfo.systemUptime - nextMenuRead > 1 {
                menuMeasurement = nil
            }
            sampleMenuBar()
        }
        let space = wingSpace
        let barHeight = menuMeasurement?.barHeight ?? 0
        menuBand = chosen.cameraHousing.map { camera in
            let bottom = min(chosen.visibleFrame.maxY, chosen.frame.maxY - max(camera.height, barHeight, NSStatusBar.system.thickness))
            return NotchMenuBand(camera: camera, bottom: bottom, space: space)
        }
        let layout = NotchLayout(screen: chosen, content: content, page: page, active: activities.count,
                                 recent: history.count, hasPlayback: playbackActive, activeProviders: activeProviders.count,
                                 hoverPreview: !fullHeight,
                                 shelfCount: page == .shelf ? FileShelf.shared.items.count : 0,
                                 measuredBodyHeight: measuredHeights[page], wingSpace: space, menuBarHeight: barHeight,
                                 canTuckUnderCamera: menuMeasurement?.canTuckUnderCamera == true)
        if layout.belowMenuBar, let camera = chosen.cameraHousing {
            // The pointer can stay over the camera or travel straight down from the
            // wing that opened the panel. Neighbouring menu buttons keep their hover.
            let compact = NotchLayout(screen: chosen, content: .idle, page: page,
                active: activities.count, recent: 0, hasPlayback: playbackActive,
                activeProviders: activeProviders.count, wingSpace: space, menuBarHeight: barHeight,
                canTuckUnderCamera: menuMeasurement?.canTuckUnderCamera == true)
            let bridge = compact.belowMenuBar ? camera : compact.frame
            cameraBridge = CGRect(x: bridge.minX, y: layout.frame.maxY - 1, width: bridge.width,
                                  height: chosen.frame.maxY - layout.frame.maxY + 2)
        } else { cameraBridge = nil }
        let surface = NotchSurface(content: content, layout: layout, page: page, fullHeight: fullHeight,
            activities: activities, activeProviders: activeProviders, history: history, select: { [weak self] in self?.select($0) },
            toggleHeight: { [weak self] in self?.toggleHeight() }, dismiss: onDismiss,
            open: { [weak self] in self?.onShowActivity(true) }, settings: onSettings,
            openShelf: { [weak self] in
                guard let self else { return }
                if !self.content.expanded { self.onShowActivity(false) }
                if self.page != .shelf { self.select(.shelf) }
            }, showResult: { [weak self] in self?.showResult($0) },
            backToActivity: { [weak self] in self?.backToActivity() }, conversations: conversations,
            media: media, audio: audio, openSound: { [weak self] in self?.openSound() }, compactPlayback: compactPlayback,
            bodyHeightChanged: { [weak self] page, height in
                DispatchQueue.main.async { self?.updateBodyHeight(height, for: page) }
            }, shelfCountChanged: { [weak self] in
                DispatchQueue.main.async {
                    guard let self, case .activity = self.content, self.page == .shelf else { return }
                    self.refresh()
                }
            })
        panel.acceptsKeyboard = content.expanded && fullHeight
        let wasBelow = scene?.surface.layout.belowMenuBar ?? false
        let animated = !placeImmediately && panel.isVisible && panel.screen == chosen &&
                       !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let scene {
            if animated && scene.surface.content.transitionID != surface.content.transitionID {
                withAnimation(.easeOut(duration: 0.16)) { scene.surface = surface }
            } else {
                scene.surface = surface
            }
        } else {
            let state = NotchScene(surface)
            scene = state
            let host = NotchHost(rootView: NotchCanvas(scene: state, theme: theme))
            host.sizingOptions = []
            let container = NotchContainer(host: host)
            self.container = container
            panel.contentView = container
        }
        container?.attached = layout.attached
        container?.tucked = layout.tuckedUnderCamera
        container?.headerHeight = layout.headerHeight
        if case .idle = content, layout.attached, panel.frame.height == layout.frame.height {
            container?.compactCenterX = layout.frame.midX
        } else {
            container?.compactCenterX = nil
        }

        if !animated {
            cancelResize()
            targetFrame = layout.frame
            panel.setFrame(layout.frame, display: true)
            returnKeyboardIfCollapsed()
        } else if targetFrame != layout.frame {
            resizeWindow(to: layout, on: chosen, wasBelow: wasBelow, compactChanged: compactChanged)
        }
        container?.alignCompactContent()
        container?.updateMask()
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func resizeWindow(to layout: NotchLayout, on screen: NSScreen, wasBelow: Bool, compactChanged: Bool) {
        let now = CACurrentMediaTime()
        var current = resize?.sample(at: now)
        var start = panel.frame
        var endSize = layout.frame.size
        resizeTop = layout.frame.maxY

        // When a wide sheet crosses the menu row, unfold or retract below the row.
        // The final compact frame can then return to the camera without sweeping across icons.
        if layout.belowMenuBar && start.maxY > resizeTop + 0.5 {
            start.size.height = max(1, min(start.height, resizeTop - start.minY))
            start.origin.y = resizeTop - start.height
        } else if !layout.belowMenuBar && wasBelow && !content.expanded && !content.isReminder {
            resizeTop = start.maxY
            endSize.height = 1
        } else if layout.tuckedUnderCamera && start.maxY < resizeTop {
            resizeTop = start.maxY
        }
        start = safePresentationFrame(start, layout: layout)
        if start != panel.frame {
            current = nil
            panel.setFrame(start, display: true)
        }

        let size = current?.size ?? start.size
        targetFrame = layout.frame
        let opening = endSize.height > size.height || (endSize.height == size.height && endSize.width > size.width)
        let wings = compactChanged && !content.expanded && !content.isReminder && abs(size.height - endSize.height) <= 16
        resize = NotchResize(from: size, velocity: current?.velocity ?? .zero, target: endSize,
                             began: now, opening: opening, playbackOnly: wings,
                             fromCenterX: current?.centerX ?? start.midX,
                             centerVelocity: current?.centerVelocity ?? 0, targetCenterX: layout.frame.midX)
        scheduleFrames(on: screen)
    }

    private func safePresentationFrame(_ proposed: CGRect, layout: NotchLayout) -> CGRect {
        menuBand?.constrain(proposed, belowMenuBar: layout.belowMenuBar, tucked: layout.tuckedUnderCamera) ?? proposed
    }

    private func updateBodyHeight(_ height: CGFloat, for measuredPage: NotchPage) {
        guard case .activity = content, page == measuredPage, height.isFinite, height > 0 else { return }
        let rounded = ceil(height)
        guard measuredHeights[page] != rounded else { return }
        measuredHeights[page] = rounded
        refresh()
    }

    private func scheduleFrames(on screen: NSScreen) {
        guard stopFrames == nil else { return }
        if #available(macOS 14, *) {
            let display = screen.displayLink(target: self, selector: #selector(advanceFrame))
            display.add(to: .main, forMode: .common)
            stopFrames = { display.invalidate() }
        } else {
            let rate = Double(max(60, min(120, screen.maximumFramesPerSecond)))
            let timer = Timer(timeInterval: 1 / rate, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.advanceFrame() }
            }
            RunLoop.main.add(timer, forMode: .common)
            stopFrames = { timer.invalidate() }
        }
    }

    @objc private func advanceFrame() {
        guard let resize else { return }
        let tick = resize.sample(at: CACurrentMediaTime())
        if tick.finished {
            panel.setFrame(targetFrame, display: true)
            cancelResize()
            returnKeyboardIfCollapsed()
        } else {
            let size = tick.size
            let frame = CGRect(x: tick.centerX - size.width / 2, y: resizeTop - size.height,
                               width: size.width, height: size.height)
            if let layout = scene?.surface.layout {
                panel.setFrame(safePresentationFrame(frame, layout: layout), display: true)
            }
        }
        container?.alignCompactContent()
    }

    private func returnKeyboardIfCollapsed() {
        // A reply editor can make the nonactivating panel key. Ordering it out
        // releases AppKit’s keyboard focus; restore only the compact, non-key overlay.
        guard case .idle = content, panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    private func cancelResize() {
        stopFrames?()
        stopFrames = nil
        resize = nil
    }

    deinit {
        hoverTimer?.invalidate()
        stopFrames?()
    }
}
