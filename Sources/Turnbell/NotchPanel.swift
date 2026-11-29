import AppKit
import QuartzCore
import SwiftUI

private enum NotchContent {
    case completion(CompletionEvent)
    case history([CompletionEvent])

    var isHistory: Bool {
        if case .history = self { return true }
        return false
    }
}

// Cutout geometry adapted from Kai Azim's DynamicNotchKit (MIT).
private extension NSScreen {
    var cameraHousing: CGRect? {
        guard let left = auxiliaryTopLeftArea, let right = auxiliaryTopRightArea else { return nil }
        let width = frame.width - left.width - right.width
        let height = safeAreaInsets.top
        guard width > 0, height > 0 else { return nil }
        return CGRect(x: frame.minX + left.width, y: frame.maxY - height, width: width, height: height)
    }
}

private struct NotchLayout {
    let frame: CGRect
    let cameraWidth: CGFloat
    let headerHeight: CGFloat
    let attached: Bool

    init(screen: NSScreen, content: NotchContent) {
        let camera = screen.cameraHousing
        attached = camera != nil
        cameraWidth = camera?.width ?? 0
        headerHeight = max(32, camera?.height ?? 0)
        let minimumWidth: CGFloat = content.isHistory ? 384 : 298
        let width = min(screen.frame.width, max(minimumWidth, cameraWidth + 224))
        let available = max(80, screen.visibleFrame.height - headerHeight - 20)
        let bodyHeight: CGFloat
        switch content {
        case .completion:
            bodyHeight = 42
        case .history(let events):
            let rows = events.isEmpty ? 80 : min(CGFloat(events.count) * 52, 240)
            bodyHeight = min(available, 52 + rows + 13)
        }
        let center = camera?.midX ?? screen.frame.midX
        // A display without a housing gets a floating pill below the menu bar.
        let top = camera == nil ? screen.visibleFrame.maxY - 6 : screen.frame.maxY
        let height = headerHeight + bodyHeight
        frame = CGRect(x: round(center - width / 2), y: top - height, width: width, height: height)
    }
}

private final class NotchWindow: NSPanel {
    var acceptsHistoryInput = false
    var dismiss: (() -> Void)?

    override var canBecomeKey: Bool { acceptsHistoryInput }
    override var canBecomeMain: Bool { false }

    // Otherwise AppKit may move the frame below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func cancelOperation(_ sender: Any?) { dismiss?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { dismiss?() }
        else { super.keyDown(with: event) }
    }
}

private final class NotchHost: NSHostingView<NotchSurface> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class NotchPanelController: NSObject, NSWindowDelegate {
    private let window: NotchWindow
    private var host: NSHostingView<NotchSurface>?
    private var content: NotchContent?
    private var pendingHide: Task<Void, Never>?
    private let onDismiss: () -> Void
    private let onShowHistory: () -> Void

    init(onDismiss: @escaping () -> Void, onShowHistory: @escaping () -> Void = {}) {
        self.onDismiss = onDismiss
        self.onShowHistory = onShowHistory
        self.window = NotchWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        super.init()
        window.title = "Turnbell"
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.isMovable = false
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.animationBehavior = .none
        window.delegate = self
        window.dismiss = onDismiss
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func showCompletion(_ event: CompletionEvent) {
        present(.completion(event))
    }

    func showHistory(_ events: [CompletionEvent]) {
        present(.history(events))
        if window.isVisible { window.makeKey() }
    }

    func updateHistory(_ events: [CompletionEvent]) {
        guard content?.isHistory == true else { return }
        present(.history(events))
    }

    func hide() {
        content = nil
        pendingHide?.cancel()
        window.ignoresMouseEvents = true
        guard window.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let layer = host?.layer else {
            window.orderOut(nil)
            return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? 1
        fade.toValue = 0
        fade.duration = 0.14
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        layer.add(fade, forKey: "notchFade")
        pendingHide = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            self?.window.orderOut(nil)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if content?.isHistory == true { onDismiss() }
    }

    @objc private func screensChanged() {
        if let content { present(content) }
    }

    private func present(_ next: NotchContent) {
        let entering = content == nil
        content = next
        pendingHide?.cancel()
        let screens = NSScreen.screens
        let screen = screens.first { $0.cameraHousing != nil }
            ?? screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let screen else {
            window.orderOut(nil)
            return
        }
        let layout = NotchLayout(screen: screen, content: next)
        let view = NotchSurface(content: next, layout: layout, dismiss: onDismiss, showHistory: onShowHistory)
        window.acceptsHistoryInput = next.isHistory
        window.ignoresMouseEvents = false
        if let host {
            host.rootView = view
        } else {
            let newHost = NotchHost(rootView: view)
            newHost.sizingOptions = []
            newHost.wantsLayer = true
            window.contentView = newHost
            host = newHost
        }
        window.setFrame(layout.frame, display: true)
        host?.layer?.removeAnimation(forKey: "notchFade")
        if entering, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.18
            host?.layer?.add(fade, forKey: "notchFade")
        }
        if !window.isVisible { window.orderFrontRegardless() }
    }
}

// The concave shoulders and rounded lower corners adapt the MIT-licensed
// NotchShape from Kai Azim's DynamicNotchKit. The floating form is for external displays.
private struct NotchOutline: Shape {
    let attached: Bool
    let expanded: Bool

    func path(in r: CGRect) -> Path {
        let bottom: CGFloat = expanded ? 25 : 18
        guard attached else {
            return RoundedRectangle(cornerRadius: bottom, style: .continuous).path(in: r)
        }
        let ear: CGFloat = expanded ? 10 : 7
        let left = r.minX + ear, right = r.maxX - ear
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: left, y: r.minY + ear), control: CGPoint(x: left, y: r.minY))
        p.addLine(to: CGPoint(x: left, y: r.maxY - bottom))
        p.addQuadCurve(to: CGPoint(x: left + bottom, y: r.maxY), control: CGPoint(x: left, y: r.maxY))
        p.addLine(to: CGPoint(x: right - bottom, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: right, y: r.maxY - bottom), control: CGPoint(x: right, y: r.maxY))
        p.addLine(to: CGPoint(x: right, y: r.minY + ear))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: right, y: r.minY))
        p.closeSubpath()
        return p
    }
}

private extension AgentSource {
    var notchTint: Color {
        switch self {
        case .codex: return Color(red: 0.56, green: 0.89, blue: 0.78)
        case .claude: return Color(red: 0.99, green: 0.66, blue: 0.49)
        }
    }
}

private struct NotchAgentMark: View {
    let source: AgentSource
    var size: CGFloat = 16

    private static let installedIcons: [AgentSource: NSImage] = {
        let bundles: [AgentSource: [String]] = [
            .codex: ["com.openai.chat", "com.openai.codex"],
            .claude: ["com.anthropic.claudefordesktop"]
        ]
        return bundles.compactMapValues { identifiers in
            for identifier in identifiers {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
                    return NSWorkspace.shared.icon(forFile: url.path)
                }
            }
            return nil
        }
    }()

    var body: some View {
        Group {
            if let icon = Self.installedIcons[source] {
                Image(nsImage: icon).resizable().renderingMode(.original)
                    .interpolation(.high).scaledToFit()
            } else {
                switch source {
                case .codex:
                    Image(systemName: "terminal.fill")
                        .font(.system(size: size, weight: .medium))
                case .claude:
                    // An open radial mark stays legible even in the narrow camera wings.
                    Canvas { context, area in
                        let center = CGPoint(x: area.width / 2, y: area.height / 2)
                        for i in 0..<12 {
                            let angle = Double(i) * .pi / 6
                            let length = size * (i.isMultiple(of: 3) ? 0.49 : 0.39)
                            var ray = Path()
                            ray.move(to: center)
                            ray.addLine(to: CGPoint(x: center.x + cos(angle) * length,
                                                    y: center.y + sin(angle) * length))
                            context.stroke(ray, with: .color(source.notchTint),
                                           style: StrokeStyle(lineWidth: size * 0.10, lineCap: .round))
                        }
                    }
                    .frame(width: size, height: size)
                }
            }
        }
        .frame(width: size + 6, height: size + 6)
        .foregroundStyle(source.notchTint)
        .accessibilityHidden(true)
    }
}

private struct NotchSurface: View {
    let content: NotchContent
    let layout: NotchLayout
    let dismiss: () -> Void
    let showHistory: () -> Void
    private let honey = Color(red: 0.96, green: 0.77, blue: 0.49)
    private let subdued = Color(white: 0.65)

    var body: some View {
        let outline = NotchOutline(attached: layout.attached, expanded: content.isHistory)
        VStack(spacing: 0) {
            switch content {
            case .completion(let event):
                completion(event)
            case .history(let events):
                history(events)
            }
        }
        .padding(.horizontal, layout.attached ? 23 : 17)
        .frame(width: layout.frame.width, height: layout.frame.height, alignment: .top)
        .background(Color.black)
        .clipShape(outline)
        .foregroundStyle(Color.white)
        .environment(\.colorScheme, .dark)
    }

    private func completion(_ event: CompletionEvent) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Button(action: showHistory) {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        HStack(spacing: 7) {
                            NotchAgentMark(source: event.source)
                            Text(event.source.displayName)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(event.source.notchTint)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(width: layout.cameraWidth)
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                                .foregroundStyle(event.source.notchTint)
                            Text("Finished").font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(Color(white: 0.83))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .frame(height: layout.headerHeight)
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                            .foregroundStyle(subdued)
                            .font(.system(size: 13, weight: .medium))
                        Text(event.project)
                            .font(.system(size: 16, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.right")
                            .foregroundStyle(subdued)
                            .font(.system(size: 9, weight: .semibold))
                        Spacer(minLength: 30)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(event.source.displayName) finished in \(event.project)")
            .accessibilityHint("Show recent turns")
            .help("Show recent turns")
            closeButton
                .padding(.bottom, 10)
        }
    }

    @ViewBuilder private func history(_ events: [CompletionEvent]) -> some View {
        HStack {
            Label {
                Text("Turnbell").font(.system(size: 12, weight: .semibold))
            } icon: {
                Image(systemName: "bell.fill").foregroundStyle(honey).font(.system(size: 12))
            }
            Spacer()
            closeButton
        }
        .frame(height: layout.headerHeight)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Recent turns")
                .font(.system(size: 23, weight: .semibold, design: .rounded))
            if !events.isEmpty {
                Text("\(events.count)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(subdued)
            }
            Spacer()
        }
        .frame(height: 52)
        if events.isEmpty {
            VStack(spacing: 6) {
                Text("No finished turns yet").font(.system(size: 14, weight: .medium))
                Text("Completed Codex and Claude turns appear here.")
                    .font(.system(size: 12))
                    .foregroundStyle(subdued)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 13).fill(Color(white: 0.075)))
            .padding(.bottom, 13)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(events, id: \.id) { event in
                        historyRow(event)
                            .overlay(alignment: .top) {
                                if event.id != events.first?.id {
                                    Rectangle().fill(Color(white: 0.16)).frame(height: 1)
                                        .padding(.leading, 55)
                                }
                            }
                    }
                }
            }
            .background(Color(white: 0.075))
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .padding(.bottom, 13)
        }
    }

    private func historyRow(_ event: CompletionEvent) -> some View {
        HStack(spacing: 11) {
            NotchAgentMark(source: event.source, size: 16)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 9).fill(event.source.notchTint.opacity(0.11)))
            VStack(alignment: .leading, spacing: 3) {
                Text(event.project)
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 5) {
                    Text(event.source.displayName).foregroundStyle(event.source.notchTint).fixedSize()
                    if let summary = event.summary, !summary.isEmpty {
                        Text("·")
                        Text(summary).lineLimit(1)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(subdued)
            }
            Spacer(minLength: 6)
            Text(event.finishedAt, format: Calendar.current.isDateInToday(event.finishedAt)
                    ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day())
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(subdued)
                .fixedSize()
            if let action = NotchSessionAction(event: event) {
                NotchSessionButton(action: action)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 52)
        .accessibilityElement(children: .contain)
    }

    private var closeButton: some View {
        Button(action: dismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color(white: 0.79))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color(white: 0.14)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss")
        .help("Dismiss")
    }
}

struct NotchSessionAction: Equatable {
    let link: URL?
    let command: String

    init?(event: CompletionEvent) {
        guard let rawID = event.sessionID, let uuid = UUID(uuidString: rawID) else { return nil }
        let id = uuid.uuidString.lowercased()
        switch event.source {
        case .codex:
            link = URL(string: "codex://threads/\(id)")
            command = "codex resume \(id)"
        case .claude:
            link = nil
            command = "claude --resume \(id)"
        }
    }
}

private struct NotchSessionButton: View {
    let action: NotchSessionAction
    @State private var copied = false

    private var availableLink: URL? {
        guard let url = action.link, NSWorkspace.shared.urlForApplication(toOpen: url) != nil else { return nil }
        return url
    }

    var body: some View {
        let link = availableLink
        let label = copied ? "Resume command copied" : (link == nil ? "Copy resume command" : "Open Codex turn")
        Button {
            if let link, NSWorkspace.shared.open(link) { return }
            let clipboard = NSPasteboard.general
            clipboard.clearContents()
            copied = clipboard.setString(action.command, forType: .string)
        } label: {
            Image(systemName: copied ? "checkmark" : (link == nil ? "doc.on.doc" : "arrow.up.right"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(copied ? Color.mint : Color(white: 0.75))
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color(white: 0.14)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            if !Task.isCancelled { copied = false }
        }
    }
}
