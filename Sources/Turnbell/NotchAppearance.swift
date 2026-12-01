import AppKit
import SwiftUI

// The concave shoulders and rounded lower corners adapt the MIT-licensed
// NotchShape from Kai Azim's DynamicNotchKit. The floating form is for external displays.
struct NotchOutline: Shape {
    static let expandedEar: CGFloat = 15
    let attached: Bool
    let tucked: Bool
    var ear: CGFloat
    var bottom: CGFloat

    init(attached: Bool, expanded: Bool, tucked: Bool = false) {
        self.attached = attached
        self.tucked = tucked
        self.ear = expanded ? Self.expandedEar : 6
        self.bottom = expanded ? 20 : 14
    }

    // DynamicNotchKit/Views/NotchShape.swift, MIT. Both radii morph with the mask.
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(ear, bottom) }
        set { ear = newValue.first; bottom = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        guard attached || tucked else {
            return RoundedRectangle(cornerRadius: bottom, style: .continuous).path(in: r)
        }
        // A tab under the housing meets its underside with a flat top and rounded lower corners.
        let shoulder = tucked ? 0 : ear
        let left = r.minX + shoulder, right = r.maxX - shoulder
        let radius = min(bottom, r.height, (right - left) / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: left, y: r.minY + shoulder), control: CGPoint(x: left, y: r.minY))
        p.addLine(to: CGPoint(x: left, y: r.maxY - radius))
        p.addQuadCurve(to: CGPoint(x: left + radius, y: r.maxY), control: CGPoint(x: left, y: r.maxY))
        p.addLine(to: CGPoint(x: right - radius, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: right, y: r.maxY - radius), control: CGPoint(x: right, y: r.maxY))
        p.addLine(to: CGPoint(x: right, y: r.minY + shoulder))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: right, y: r.minY))
        p.closeSubpath()
        return p
    }
}

extension AgentSource {
    var notchTint: Color {
        switch self {
        case .codex: return Color(.sRGB, red: 0.42, green: 0.68, blue: 1)
        case .claude: return Color(red: 0.99, green: 0.66, blue: 0.49)
        }
    }
}

struct NotchAgentMark: View {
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

struct NotchSessionButton: View {
    @Environment(\.notchAccent) private var accent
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
                .foregroundStyle(copied ? accent : Color(white: 0.75))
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
