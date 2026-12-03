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
    static let completionInset: CGFloat = 22
    static let completionTextIndent: CGFloat = 32 // 24pt provider badge and 8pt gap
    static let completionExcerptGap: CGFloat = 2
    static let completionLineHeight: CGFloat = 14
    static let completionBottom: CGFloat = 10
    var horizontalInset: CGFloat { (attached ? NotchOutline.expandedEar : 0) + Self.contentInset }

    let frame: CGRect
    let uncrowdedSize: CGSize
    let cameraWidth: CGFloat
    let attached: Bool
    let compact: CompactNotchMetrics
    let compactRowHeight: CGFloat

    /// Expanded controls normally flank the camera. In a crowded menu bar the same row moves below it.
    let headerTopInset: CGFloat
    let headerRowHeight: CGFloat
    var headerHeight: CGFloat { headerTopInset + headerRowHeight }
    var headerCameraWidth: CGFloat { headerTopInset > 0 ? 0 : cameraWidth }

    func isSoundPoint(_ point: CGPoint, in frame: CGRect) -> Bool {
        frame.contains(point) && compact.isSoundWing(point.x, in: frame)
    }

    func openingOpacity(at presented: CGSize, widthTravel: CGFloat = 4 * NotchLayout.contentInset) -> Double {
        // Reveal text as the sides approach their final positions and the first row clears the menu.
        let widthProgress = 1 - (frame.width - presented.width) / widthTravel
        let firstRowBottom = min(frame.height, headerHeight)
        let rowTravel = min(20, firstRowBottom)
        let heightProgress = 1 - (firstRowBottom - presented.height) / max(1, rowTravel)
        let t = max(0, min(1, widthProgress, heightProgress))
        return Double(t * t * (3 - 2 * t))
    }

    @MainActor init(screen: any NotchDisplayGeometry, content: NotchContent, page: NotchPage, active: Int, recent: Int,
                    hasPlayback: Bool = false, hasPlayerMark: Bool = true, activeProviders: Int = 0, hoverPreview: Bool = false,
                    shelfCount: Int = 0, measuredBodyHeight: CGFloat? = nil,
                    wingSpace: CompactWingSpace = .unrestricted, menuBarHeight: CGFloat = 0,
                    headerWingSpace: CompactWingSpace? = nil) {
        let camera = screen.cameraHousing
        attached = camera != nil
        cameraWidth = camera?.width ?? 0
        let housingHeight = camera?.height ?? 0
        let hasIndicators = hasPlayback || activeProviders > 0
        let barHeight = max(housingHeight, menuBarHeight, NSStatusBar.system.thickness,
                            screen.frame.maxY - screen.visibleFrame.maxY)
        compact = CompactNotchMetrics(height: camera?.height ?? 28, cameraWidth: cameraWidth,
                                      activeProviders: activeProviders, hasPlayback: hasPlayback,
                                      hasPlayerMark: hasPlayerMark, wingSpace: attached ? wingSpace : .unrestricted)
        compactRowHeight = camera?.height ?? (hasIndicators ? 28 : 13)
        let idle: Bool
        if case .idle = content { idle = true } else { idle = false }

        let naturalWidth: CGFloat
        let headerInset: CGFloat
        switch content {
        case .idle:
            naturalWidth = hasIndicators ? compact.width : (camera?.width ?? 58)
            headerInset = 0
        case .completion:
            naturalWidth = max(310, cameraWidth + 211)
            headerInset = attached ? Self.completionInset : 16
        case .appReminder:
            naturalWidth = max(335, cameraWidth + 211)
            headerInset = 21
        case .conversation:
            naturalWidth = max(430, cameraWidth + 230)
            headerInset = attached ? 27 : 16
        case .activity:
            naturalWidth = max(390, cameraWidth + 218)
            headerInset = (attached ? NotchOutline.expandedEar : 0) + Self.contentInset
        }
        let desktop = screen.visibleFrame
        // On a camera display keep the body centered on the hardware, including with a side Dock.
        let centeredWidth = camera.map { 2 * min($0.midX - desktop.minX, desktop.maxX - $0.midX) }
        let widthLimit = idle && attached ? screen.frame.width : (centeredWidth ?? desktop.width)
        let width = max(1, min(naturalWidth, widthLimit))
        let wing = max(0, (width - cameraWidth) / 2)
        let headerSpace = headerWingSpace ?? wingSpace
        let availableWing = min(headerSpace.leading, headerSpace.trailing)
        let standardHeaderHeight = max(29, housingHeight)
        // Existing header labels align with the inside of the body's side padding. If the
        // menu reaches those positions, move the full row below its hit targets.
        if attached, case .activity = content {
            // Read-only activity and battery labels sit beside the camera. The toolbar
            // begins below the native menu so all its buttons remain reachable.
            headerTopInset = 0
            headerRowHeight = barHeight
        } else if attached, !idle, wing - headerInset + 1 > availableWing {
            // The silhouette fills the top edge. Only the labels move below native menu items.
            headerTopInset = barHeight + 3
            if case .completion = content { headerRowHeight = 24 }
            else { headerRowHeight = 14 }
        } else {
            headerTopInset = 0
            headerRowHeight = attached && !idle && wing > availableWing
                ? max(standardHeaderHeight, barHeight) : standardHeaderHeight
        }
        let top = attached ? screen.frame.maxY : screen.frame.maxY - barHeight - 4
        let availableHeight = max(0, top - desktop.minY - 8)
        let header = headerTopInset + headerRowHeight
        var center = camera?.midX ?? screen.frame.midX
        let height: CGFloat
        switch content {
        case .idle:
            height = compactRowHeight
            if attached { center += (compact.trailingWidth - compact.leadingWidth) / 2 }
        case .completion(let event):
            if headerTopInset > 0 {
                let textWidth = max(1, width - 2 * Self.completionInset - Self.completionTextIndent)
                let rows = event.previewText.map { text in
                    let ink = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)])
                    return ink.width <= textWidth ? 1 : 2
                } ?? 0
                height = header + Self.completionBottom + (rows == 0 ? 0 : Self.completionExcerptGap + CGFloat(rows) * Self.completionLineHeight)
            } else {
                height = header + (event.previewText == nil ? 43 : 62)
            }
        case .appReminder:
            height = header + 60
        case .conversation(let event):
            let contentWidth = max(1, width - 44)
            let text = (event.summary ?? "") as NSString
            let summaryHeight = text.boundingRect(with: CGSize(width: contentWidth, height: 150),
                options: [.usesLineFragmentOrigin], attributes: [.font: NSFont.systemFont(ofSize: 13)]).height
            let readingArea = min(135, max(70, ceil(summaryHeight) + 18))
            height = header + 105 + readingArea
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
            height = header + toolbar + rows + Self.contentInset
        }
        let bounds = idle && attached ? screen.frame : desktop
        let h = min(availableHeight, height)
        let x = min(max(round(center - width / 2), bounds.minX), bounds.maxX - width)
        frame = CGRect(x: x, y: top - h, width: width, height: h)
        // Menu clearance can move controls into a second row. Keep the motion's duration
        // tied to the same compact and expanded sizes as the original single-row notch.
        if idle, hasIndicators {
            // The original playback state included both a player mark and bars for any sound source.
            let usual = CompactNotchMetrics(height: camera?.height ?? 28, cameraWidth: cameraWidth,
                                            activeProviders: activeProviders, hasPlayback: hasPlayback, hasPlayerMark: true)
            uncrowdedSize = CGSize(width: attached ? usual.width : min(usual.width, widthLimit),
                                    height: attached ? housingHeight : min(28, availableHeight))
        } else if case .completion(let event) = content, headerTopInset > 0 {
            let usualHeight = standardHeaderHeight + (event.previewText == nil ? 43 : 62)
            uncrowdedSize = CGSize(width: width, height: min(availableHeight, usualHeight))
        } else {
            let usualHeight = idle ? height : height - header + standardHeaderHeight
            uncrowdedSize = CGSize(width: width, height: min(availableHeight, usualHeight))
        }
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
        // Fade the controls before the retracting bottom edge reaches the toolbar.
        return .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.055)),
                           removal: .opacity.animation(.easeOut(duration: 0.075)))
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
                .opacity((surface.content.expanded || surface.content.isReminder) && !reduceMotion
                    ? surface.layout.openingOpacity(at: area.size) : 1)
                .id(surface.content.transitionID)
                .transition(reduceMotion ? .identity : surface.contentTransition)
                .frame(width: area.size.width, height: area.size.height, alignment: .top)
        }
        .notchTheme(theme)
    }
}

private struct NotchBackdropHeader: View {
    @ObservedObject var scene: NotchScene
    let theme: NotchTheme

    var body: some View {
        let surface = scene.surface
        if case .activity = surface.content {
            NotchActivityHeader(count: surface.activities.count, cameraWidth: surface.layout.cameraWidth)
                .padding(.horizontal, surface.layout.horizontalInset)
                .frame(width: surface.layout.frame.width, height: surface.layout.headerRowHeight)
                .foregroundStyle(.white)
                .environment(\.colorScheme, .dark)
                .notchTheme(theme)
        }
    }
}

/// Keep the visible silhouette separate from the clickable region over native menus.
private final class NotchContainer: NSView {
    private let host: NSView
    private let silhouette = CAShapeLayer()
    private let fill = CAGradientLayer()
    private var backdrop: NSPanel?
    private let backdropShape = CAShapeLayer()
    private var backdropHeader: NSHostingView<NotchBackdropHeader>?
    private var activityHeaderLayout: NotchLayout?
    private var revealMenu = false
    var menuHitArea: CGRect?
    var attached = true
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

    // One passive surface draws the entire outline from top to bottom. The interactive
    // window above it can then leave native menu targets clear without a visible seam.
    func placeBackdrop(on screen: NSScreen, scene: NotchScene, theme: NotchTheme) {
        guard let window, let camera = screen.cameraHousing else { removeBackdrop(); return }
        let width = max(camera.width + 290, scene.surface.layout.frame.width + 32)
        let height = max(480, scene.surface.layout.frame.height + 32)
        let canvas = CGRect(x: round(camera.midX - width / 2), y: screen.frame.maxY - height,
                            width: width, height: height)
        if backdrop == nil {
            let panel = NotchWindow(contentRect: canvas, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
            panel.title = "Notch backdrop"
            panel.level = window.level
            panel.collectionBehavior = window.collectionBehavior
            panel.isOpaque = false
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.backgroundColor = .clear
            panel.ignoresMouseEvents = true
            panel.contentView?.wantsLayer = true
            backdropShape.fillColor = NSColor.black.cgColor
            panel.contentView?.layer?.addSublayer(backdropShape)
            fill.removeFromSuperlayer()
            let header = NSHostingView(rootView: NotchBackdropHeader(scene: scene, theme: theme))
            header.sizingOptions = []
            panel.contentView?.addSubview(header)
            backdropHeader = header
            backdrop = panel
            layer?.backgroundColor = NSColor.black.withAlphaComponent(0.02).cgColor
        }
        guard let backdrop else { return }
        if backdrop.frame != canvas { backdrop.setFrame(canvas, display: true) }
        // Keep the outgoing labels anchored beside the camera until they finish fading.
        if case .activity = scene.surface.content {
            let layout = scene.surface.layout
            activityHeaderLayout = layout
            backdropHeader?.frame = CGRect(x: layout.frame.minX - canvas.minX, y: height - layout.headerRowHeight,
                                           width: layout.frame.width, height: layout.headerRowHeight)
        }
        updateMask()
        if !backdrop.isVisible { backdrop.order(.below, relativeTo: window.windowNumber) }
    }

    func removeBackdrop() {
        guard let backdrop else { return }
        backdrop.orderOut(nil)
        backdropShape.removeFromSuperlayer()
        backdropHeader = nil
        activityHeaderLayout = nil
        self.backdrop = nil
        revealMenu = false
        layer?.insertSublayer(fill, at: 0)
        layer?.backgroundColor = nil
        updateMask()
    }

    func updateBackdropVisibility(at point: CGPoint) {
        guard let window, let menuHitArea else { return }
        let inMenu = point.y >= menuHitArea.minY && point.y <= menuHitArea.maxY
        let overControl = inMenu && (point.x < menuHitArea.minX || point.x >= menuHitArea.maxX)
        let nearPanel = point.x >= window.frame.minX - 6 && point.x <= window.frame.maxX + 6
        guard revealMenu != (overControl && nearPanel) else { return }
        revealMenu = overControl && nearPanel
        updateMask()
    }

    // A new provider can extend just the left edge. Keep the content at its final
    // screen coordinates while the window reveals it, clear of the physical camera.
    func alignCompactContent() {
        guard let window else { return }
        let offset = (compactCenterX ?? window.frame.midX) - window.frame.midX
        let origin = CGPoint(x: bounds.minX + offset, y: bounds.minY)
        if host.frame.origin != origin { host.setFrameOrigin(origin) }
    }

    func updateMask() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        silhouette.frame = bounds
        let outline = NotchOutline.panelPath(in: bounds, attached: attached, headerHeight: headerHeight)
        if let window, let menuHitArea, let backdrop {
            let frame = window.frame
            let interactive = NotchOutline.interactivePath(outline, frame: frame, menuHitArea: menuHitArea)
            silhouette.path = interactive
            // Draw the camera and rounded body as one path on a fixed canvas.
            // No independently resizing fill can clip the advancing bottom edge.
            let canvas = CGRect(origin: .zero, size: backdrop.frame.size)
            var offset = CGAffineTransform(translationX: frame.minX - backdrop.frame.minX,
                                           y: canvas.height - bounds.height)
            backdropShape.frame = canvas
            backdropShape.path = (revealMenu ? interactive : outline).copy(using: &offset)
            if let activityHeaderLayout {
                backdropHeader?.alphaValue = revealMenu ? 0 : activityHeaderLayout.openingOpacity(
                    at: bounds.size, widthTravel: 2 * NotchLayout.contentInset)
            }
        } else {
            silhouette.path = outline
            fill.frame = bounds
        }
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
    var timingDistance: CGFloat?

    // The compositor can present the foreground one refresh behind the black shell.
    // Fade it in the slow first part of collapse, then restore it for the compact row.
    func collapsingOpacity(at time: TimeInterval) -> CGFloat {
        let elapsed = max(0, time - began)
        let fadeOut = max(0, 1 - elapsed / 0.045)
        let fadeIn = min(1, max(0, (elapsed - 0.125) / 0.055))
        return max(fadeOut * fadeOut, fadeIn)
    }

    func sample(at time: TimeInterval) -> (size: CGSize, velocity: CGSize, centerX: CGFloat, centerVelocity: CGFloat, finished: Bool) {
        let elapsed = max(0, time - began)
        let width = abs(target.width - from.width), height = abs(target.height - from.height)
        let travel = min(1, (timingDistance ?? max(width, height)) / 220)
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
    private var menuHitArea: CGRect?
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
        menuHitArea = nil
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
        container?.removeBackdrop()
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

    private var compactWingSpace: CompactWingSpace {
        menuMeasurement?.compactSpace ?? (readMenuBar == nil ? .unrestricted : .init(leading: 0, trailing: 0))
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
        if let menuHitArea {
            if point.y >= menuHitArea.minY && point.y <= menuHitArea.maxY &&
                (point.x < menuHitArea.minX || point.x >= menuHitArea.maxX) { return false }
        } else if let screen = panel.screen,
                  point.y >= min(screen.visibleFrame.maxY, screen.frame.maxY - NSStatusBar.system.thickness) {
            return false
        }
        return activationFrame().contains(point)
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
        container?.updateBackdropVisibility(at: point)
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
        scheduleHoverSampling(responsive: content.expanded || content.isReminder || movingNearby || hover.since != nil || (hover.outsideSince != nil && !hover.waitingForEntry))
        switch action {
        case .show:
            lastHoverOpenedAt = Date()
            let overSound = playbackActive && targetFrame.contains(point) &&
                scene?.surface.layout.isSoundPoint(point, in: targetFrame) == true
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
            container?.removeBackdrop()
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
        let compactSpace = compactWingSpace
        let headerSpace = menuMeasurement?.space ?? compactSpace
        let barHeight = menuMeasurement?.barHeight ?? 0
        let layout = NotchLayout(screen: chosen, content: content, page: page, active: activities.count,
                                 recent: history.count, hasPlayback: playbackActive,
                                 hasPlayerMark: compactPlayback?.player != nil || compactPlayback?.app != nil,
                                 activeProviders: activeProviders.count,
                                 hoverPreview: !fullHeight,
                                 shelfCount: page == .shelf ? FileShelf.shared.items.count : 0,
                                 measuredBodyHeight: measuredHeights[page], wingSpace: compactSpace, menuBarHeight: barHeight,
                                 headerWingSpace: headerSpace)
        menuHitArea = chosen.cameraHousing.map { camera in
            let space = menuMeasurement?.menuSpace ?? compactSpace
            let left = max(space.leading, layout.compact.leadingWidth)
            let right = max(space.trailing, layout.compact.trailingWidth)
            let bottom = min(chosen.visibleFrame.maxY, chosen.frame.maxY - max(camera.height, barHeight, NSStatusBar.system.thickness))
            let x = max(chosen.frame.minX, camera.minX - left)
            return CGRect(x: x, y: bottom, width: min(chosen.frame.maxX, camera.maxX + right) - x,
                          height: camera.maxY - bottom)
        }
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
        let previousLayout = scene?.surface.layout
        panel.acceptsKeyboard = content.expanded && fullHeight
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
        container?.menuHitArea = menuHitArea
        container?.headerHeight = layout.attached ? max(29, chosen.cameraHousing?.height ?? 0) : 29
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
            let now = CACurrentMediaTime()
            let current = resize?.sample(at: now)
            let size = current?.size ?? panel.frame.size
            targetFrame = layout.frame
            let opening = layout.frame.height > size.height ||
                (layout.frame.height == size.height && layout.frame.width > size.width)
            let wingResize = compactChanged && !content.expanded && !content.isReminder && abs(size.height - layout.frame.height) <= 16
            resize = NotchResize(from: size, velocity: current?.velocity ?? .zero, target: layout.frame.size,
                                 began: now, opening: opening, playbackOnly: wingResize,
                                 fromCenterX: current?.centerX ?? panel.frame.midX,
                                 centerVelocity: current?.centerVelocity ?? 0, targetCenterX: layout.frame.midX)
            if current == nil, let previousLayout {
                let a = previousLayout.uncrowdedSize, b = layout.uncrowdedSize
                resize?.timingDistance = max(abs(b.width - a.width), abs(b.height - a.height))
            }
            scheduleFrames(on: chosen)
        }
        container?.alignCompactContent()
        container?.updateMask()
        if !panel.isVisible { panel.orderFrontRegardless() }
        if let scene { container?.placeBackdrop(on: chosen, scene: scene, theme: theme) }
        container?.updateBackdropVisibility(at: NSEvent.mouseLocation)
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
        let now = CACurrentMediaTime()
        let tick = resize.sample(at: now)
        // Commit window geometry, hit testing and the silhouette in the same display pass.
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.allowsImplicitAnimation = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {
            CATransaction.commit()
            NSAnimationContext.endGrouping()
        }
        if case .idle = content, container?.attached == true, !resize.opening, !resize.playbackOnly,
           resize.from.height > resize.target.height {
            container?.alphaValue = resize.collapsingOpacity(at: now)
        } else {
            container?.alphaValue = 1
        }
        if tick.finished {
            panel.setFrame(targetFrame, display: false)
            cancelResize()
            returnKeyboardIfCollapsed()
        } else {
            let size = tick.size
            panel.setFrame(CGRect(x: tick.centerX - size.width / 2, y: targetFrame.maxY - size.height,
                                  width: size.width, height: size.height), display: false)
        }
        container?.alignCompactContent()
        container?.updateMask()
    }

    private func returnKeyboardIfCollapsed() {
        // A reply editor can make the nonactivating panel key. Ordering it out
        // releases AppKit’s keyboard focus; restore only the compact, non-key overlay.
        guard case .idle = content, panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    private func cancelResize() {
        container?.alphaValue = 1
        stopFrames?()
        stopFrames = nil
        resize = nil
    }

    deinit {
        hoverTimer?.invalidate()
        stopFrames?()
    }
}
