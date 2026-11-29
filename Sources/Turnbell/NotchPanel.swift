import AppKit
import Combine
import QuartzCore
import SwiftUI

enum NotchPage { case activity, sound, shelf }
enum NotchContent {
    case idle, completion(CompletionEvent), activity, conversation(CompletionEvent)

    var expanded: Bool {
        switch self {
        case .activity, .conversation: return true
        case .idle, .completion: return false
        }
    }

    var transitionID: String {
        switch self {
        case .idle: return "idle"
        case .completion(let event): return "completed-" + event.id.uuidString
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

struct NotchLayout {
    let frame: CGRect
    let cameraWidth: CGFloat
    let headerHeight: CGFloat
    let attached: Bool

    init(screen: NSScreen, content: NotchContent, page: NotchPage, active: Int, recent: Int, hasPlayback: Bool = false) {
        let camera = screen.cameraHousing
        attached = camera != nil
        cameraWidth = camera?.width ?? 0
        headerHeight = max(29, camera?.height ?? 0)
        let width, height: CGFloat
        switch content {
        case .idle:
            height = camera?.height ?? (hasPlayback ? 28 : 13)
            let metrics = CompactPlaybackMetrics(height: height)
            width = hasPlayback ? metrics.width(camera: cameraWidth) : (camera?.width ?? 58)
        case .completion(let event):
            width = max(310, cameraWidth + 211)
            height = headerHeight + (event.summary?.isEmpty == false ? 62 : 43)
        case .conversation(let event):
            width = max(430, cameraWidth + 230)
            let contentWidth = min(screen.frame.width, width) - 44
            let text = (event.summary ?? "") as NSString
            let summaryHeight = text.boundingRect(with: CGSize(width: contentWidth, height: 150),
                options: [.usesLineFragmentOrigin], attributes: [.font: NSFont.systemFont(ofSize: 13)]).height
            let readingArea = min(135, max(70, ceil(summaryHeight) + 18))
            height = min(screen.visibleFrame.height - 12, headerHeight + 105 + readingArea)
        case .activity:
            width = max(390, cameraWidth + 218)
            let rows: CGFloat
            switch page {
            case .shelf:
                rows = 176
            case .sound:
                rows = 128
            case .activity:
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

@MainActor
private final class NotchScene: ObservableObject {
    @Published var surface: NotchSurface
    init(_ surface: NotchSurface) { self.surface = surface }
}

// Adapted from DynamicNotchKit's Views/NotchView.swift and Utility/BlurModifier.swift,
// commit cd0b3e52d537db115ad3a9d89601f20e0bee8d27 (Kai Azim, MIT).
// Keep the content at its final layout size while the top-anchored silhouette opens.
private struct NotchReveal: ViewModifier {
    var amount: CGFloat
    func body(content: Content) -> some View {
        content
            .scaleEffect(x: 1, y: 0.60 + 0.40 * amount, anchor: .top)
            .blur(radius: 8 * (1 - amount))
            .opacity(amount)
    }
}

private struct NotchCanvas: View {
    @ObservedObject var scene: NotchScene
    var body: some View {
        GeometryReader { area in
            let surface = scene.surface
            surface
                .fixedSize()
                .id(surface.content.transitionID)
                .transition(.modifier(active: NotchReveal(amount: 0), identity: NotchReveal(amount: 1)))
                .frame(width: area.size.width, height: area.size.height, alignment: .top)
        }
    }
}

/// The opaque fill and its mask resize together in the window compositor. Keeping
/// them outside the content transition also clips the outgoing text during a reversal.
private final class NotchContainer: NSView {
    private let silhouette = CAShapeLayer()
    private let fill = CAGradientLayer()
    var attached = true
    var headerHeight = CGFloat(32)

    init(host: NSView) {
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

    func updateMask() {
        let openness = max(0, min(1, (bounds.height - headerHeight - 4) / 75))
        var shape = NotchOutline(attached: attached, expanded: false)
        shape.animatableData = .init(6 + 9 * openness, 14 + 6 * openness)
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

/// Analytic spring for the native hit window. Retargeting retains the current
/// position and velocity, even when a file drop or click interrupts a hover.
struct NotchResize {
    let from: CGSize
    let velocity: CGSize
    let target: CGSize
    let began: TimeInterval
    let opening: Bool

    func sample(at time: TimeInterval) -> (size: CGSize, velocity: CGSize, finished: Bool) {
        let t = max(0, time - began)
        let omega = 2 * Double.pi / (opening ? 0.40 : 0.42)
        let damping = opening ? 0.84 : 1.0
        func axis(_ initial: Double, _ speed: Double, _ goal: Double) -> (Double, Double) {
            let a = initial - goal
            let decay = damping * omega
            let envelope = exp(-decay * t)
            if damping == 1 {
                let b = speed + omega * a
                let offset = a + b * t
                return (goal + envelope * offset, envelope * (b - omega * offset))
            }
            let frequency = omega * sqrt(1 - damping * damping)
            let b = (speed + decay * a) / frequency
            let c = cos(frequency * t), s = sin(frequency * t)
            let offset = a * c + b * s
            let derivative = frequency * (-a * s + b * c)
            return (goal + envelope * offset, envelope * (derivative - decay * offset))
        }
        let x = axis(from.width, velocity.width, target.width)
        let y = axis(from.height, velocity.height, target.height)
        let finished = t >= 0.85 ||
            (abs(x.0 - target.width) < 0.5 && abs(y.0 - target.height) < 0.5 &&
             abs(x.1) < 8 && abs(y.1) < 8)
        if finished { return (target, .zero, true) }
        return (CGSize(width: x.0, height: y.0), CGSize(width: x.1, height: y.1), false)
    }
}

private final class NotchHost: NSHostingView<NotchCanvas> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class NotchPanelController: NSObject {
    private let panel: NotchWindow
    private var scene: NotchScene?
    private var container: NotchContainer?
    private var resize: NotchResize?
    private var targetFrame = CGRect.zero
    private var stopFrames: (() -> Void)?
    private let conversations: NotchConversationModel
    private let media: MediaController
    private let audio: SystemAudio
    private var audioChanges: AnyCancellable?
    private var compactPlayback: CompactPlayback?
    private var pauseExpiry: DispatchWorkItem?
    private var content = NotchContent.idle {
        didSet {
            if case .conversation = oldValue {
                if case .conversation = content { return }
                conversations.close()
            }
        }
    }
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

    var isReadingCompletion: Bool {
        guard case .completion = content, panel.isVisible else { return false }
        return activationFrame().contains(NSEvent.mouseLocation)
    }

    init(onDismiss: @escaping () -> Void, onShowActivity: @escaping (Bool) -> Void,
         onSettings: @escaping () -> Void, conversations: NotchConversationModel? = nil,
         media: MediaController? = nil, audio: SystemAudio? = nil) {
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
        // Published changes are delivered before assignment. Read the settled pair of
        // player and system-output states on the next pass of the main queue.
        audioChanges = self.media.objectWillChange.merge(with: self.audio.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.updatePlayback() }
        updatePlayback()
        screensChanged()
    }

    private func updatePlayback() {
        let player = media.compactPlayer(outputPlayers: audio.outputPlayers)
        if player != nil || audio.hasOtherOutput {
            pauseExpiry?.cancel()
            pauseExpiry = nil
            setPlayback(.init(player: player, playing: true))
        } else if let track = media.nowPlaying, !track.isPlaying, compactPlayback?.player == track.player {
            // Boring Notch's default pause grace is three seconds. Keep the player
            // clickable during that interval, with restful bars rather than a loop.
            guard pauseExpiry == nil else { return }
            setPlayback(.init(player: track.player, playing: false))
            let expiry = DispatchWorkItem { [weak self] in
                self?.pauseExpiry = nil
                self?.setPlayback(nil)
            }
            pauseExpiry = expiry
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: expiry)
        } else {
            pauseExpiry?.cancel()
            pauseExpiry = nil
            setPlayback(nil)
        }
    }

    private func setPlayback(_ playback: CompactPlayback?) {
        guard compactPlayback != playback else { return }
        compactPlayback = playback
        if case .idle = content, isHoverEnabled { refresh() }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isHoverEnabled else { return }
        isHoverEnabled = enabled
        hover = NotchHover()
        hoverTimer?.invalidate()
        hoverTimer = nil
        guard enabled else {
            cancelResize()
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
        refresh()
    }

    func showHistory(_ events: [CompletionEvent], pinned: Bool = true) {
        guard isHoverEnabled else { return }
        history = events
        conversations.update(history: events)
        let entering = !content.expanded
        if entering { page = .activity }
        content = .activity
        self.pinned = pinned
        hover = NotchHover()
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
        // The completion itself opens its exact result. Keep that click target in
        // place while the pointer rests on it, including during the resize.
        if case .completion = content { return }
        let inside = activationFrame().contains(point)
        let action = hover.action(inside: inside, expanded: content.expanded, pinned: pinned,
                                  at: ProcessInfo.processInfo.systemUptime)
        switch action {
        case .show:
            lastHoverOpenedAt = Date()
            let wing = CompactPlaybackMetrics(height: targetFrame.height)
            let overSound = compactPlayback != nil && wing.isWing(point.x, in: targetFrame)
            onShowActivity(false)
            if overSound { select(.sound) }
        case .close: onDismiss()
        case nil: break
        }
    }

    private func showResult(_ event: CompletionEvent) {
        if !content.expanded { onShowActivity(true) } // Retire the reminder's dismissal timer.
        pinned = true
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
        onShowActivity(true)
        select(.sound)
    }

    private func togglePin() {
        pinned.toggle()
        hover = NotchHover()
        refresh()
    }

    private func refresh() {
        guard isHoverEnabled, let chosen = screen(at: NSEvent.mouseLocation) else {
            cancelResize()
            panel.orderOut(nil)
            return
        }
        let layout = NotchLayout(screen: chosen, content: content, page: page,
                                 active: activities.count, recent: history.count, hasPlayback: compactPlayback != nil)
        let surface = NotchSurface(content: content, layout: layout, page: page, pinned: pinned,
            activities: activities, history: history, select: { [weak self] in self?.select($0) },
            togglePin: { [weak self] in self?.togglePin() }, dismiss: onDismiss,
            open: { [weak self] in self?.onShowActivity(true) }, settings: onSettings,
            openShelf: { [weak self] in
                guard let self else { return }
                if !self.content.expanded { self.onShowActivity(false) }
                if self.page != .shelf { self.select(.shelf) }
            }, showResult: { [weak self] in self?.showResult($0) },
            backToActivity: { [weak self] in self?.backToActivity() }, conversations: conversations,
            media: media, audio: audio, openSound: { [weak self] in self?.openSound() }, compactPlayback: compactPlayback)
        panel.pinned = content.expanded && pinned
        let anchored = abs(targetFrame.midX - layout.frame.midX) < 1 &&
                       abs(targetFrame.maxY - layout.frame.maxY) < 1
        let animated = panel.isVisible && anchored && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let scene {
            if animated && scene.surface.content.transitionID != surface.content.transitionID {
                withAnimation(.easeInOut(duration: 0.24)) { scene.surface = surface }
            } else {
                scene.surface = surface
            }
        } else {
            let state = NotchScene(surface)
            scene = state
            let host = NotchHost(rootView: NotchCanvas(scene: state))
            host.sizingOptions = []
            let container = NotchContainer(host: host)
            self.container = container
            panel.contentView = container
        }
        container?.attached = layout.attached
        container?.headerHeight = layout.headerHeight

        if !animated {
            cancelResize()
            targetFrame = layout.frame
            panel.setFrame(layout.frame, display: true)
        } else if targetFrame != layout.frame {
            let now = CACurrentMediaTime()
            let current = resize?.sample(at: now)
            let size = current?.size ?? panel.frame.size
            targetFrame = layout.frame
            resize = NotchResize(from: size, velocity: current?.velocity ?? .zero, target: layout.frame.size,
                                 began: now, opening: layout.frame.height > size.height || (layout.frame.height == size.height && layout.frame.width > size.width))
            scheduleFrames(on: chosen)
        }
        container?.updateMask()
        if !panel.isVisible { panel.orderFrontRegardless() }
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
        } else {
            let size = tick.size
            panel.setFrame(CGRect(x: targetFrame.midX - size.width / 2, y: targetFrame.maxY - size.height,
                                  width: size.width, height: size.height), display: true)
        }
    }

    private func cancelResize() {
        stopFrames?()
        stopFrames = nil
        resize = nil
    }

    deinit {
        pauseExpiry?.cancel()
        hoverTimer?.invalidate()
        stopFrames?()
    }
}
