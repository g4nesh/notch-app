import AppKit
import ImageIO
import SwiftUI

/// Use the providers' own menu-bar artwork when their desktop apps are installed.
struct CompactAgentMark: View {
    let source: AgentSource
    let size: CGFloat
    @State private var templates: [AgentSource: CGImage] = [:]

    // Resolving bundles can require a Launch Services lookup. Do it once, off the UI thread.
    private static let loadTemplates = Task.detached(priority: .utility) {
        func image(in identifiers: [String], named name: String) -> CGImage? {
            for identifier in identifiers {
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier),
                      let bundle = Bundle(url: url) else { continue }
                for suffix in ["@2x", ""] {
                    guard let file = bundle.url(forResource: name + suffix, withExtension: "png"),
                          let data = CGImageSourceCreateWithURL(file as CFURL, nil),
                          let image = CGImageSourceCreateImageAtIndex(data, 0, nil) else { continue }
                    return image
                }
            }
            return nil
        }
        let result: [AgentSource: CGImage?] = [
            .codex: image(in: ["com.openai.chat", "com.openai.codex"], named: "chatgptTemplate"),
            .claude: image(in: ["com.anthropic.claudefordesktop"], named: "TrayIconTemplate")
        ]
        return result.compactMapValues { $0 }
    }

    var body: some View {
        Group {
            if let template = templates[source] {
                Image(decorative: template, scale: 2)
                    .renderingMode(.template)
                    .resizable().interpolation(.high).scaledToFit()
                    // Claude's tray template includes a wide transparent margin.
                    .scaleEffect(source == .claude ? 1.3 : 1)
            } else {
                Image(systemName: source == .codex ? "terminal" : "asterisk")
                    .resizable().scaledToFit().padding(1)
            }
        }
        .foregroundStyle(source == .codex ? Color.white : source.notchTint)
        .frame(width: size, height: size)
        .clipped()
        .accessibilityHidden(true)
        .task { templates = await Self.loadTemplates.value }
    }
}
