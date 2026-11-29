import AppKit
import SwiftUI

private enum HookAction: String {
    case status, install, remove
}

private struct HookReply {
    let succeeded: Bool
    let message: String
}

@MainActor
final class ConnectionsController {
    private var window: NSWindow?
    private let model = ConnectionsModel()

    func show(preview: @escaping (AgentSource) -> Void) {
        if window == nil {
            let view = ConnectionsView(model: model, preview: preview)
            let controller = NSHostingController(rootView: view)
            let panel = NSWindow(contentViewController: controller)
            panel.title = "Turnbell Connections"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.styleMask = [.titled, .closable, .fullSizeContentView]
            panel.isReleasedWhenClosed = false
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.setContentSize(NSSize(width: 420, height: 440))
            panel.center()
            window = panel
        }
        model.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
private final class ConnectionsModel: ObservableObject {
    @Published var installed: [AgentSource: Bool] = [:]
    @Published var working = Set<AgentSource>()
    @Published var errors: [AgentSource: String] = [:]

    func refresh() { for source in AgentSource.allCases { run(.status, for: source) } }

    func run(_ action: HookAction, for source: AgentSource) {
        guard working.insert(source).inserted else { return }
        errors[source] = nil
        let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/turnbell-hook")
        Task {
            let reply = await Task.detached(priority: .userInitiated) {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = executable
                process.arguments = [action.rawValue, source.rawValue]
                process.standardOutput = pipe
                process.standardError = pipe
                do {
                    try process.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    return HookReply(succeeded: process.terminationStatus == 0,
                        message: String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                } catch {
                    return HookReply(succeeded: false, message: "Open the built Turnbell.app to manage connections.")
                }
            }.value
            working.remove(source)
            if reply.succeeded {
                switch action {
                case .status: installed[source] = reply.message == "installed"
                case .install: installed[source] = true
                case .remove: installed[source] = false
                }
            } else {
                errors[source] = reply.message.isEmpty ? "The hook could not be updated." : reply.message
            }
        }
    }
}

private struct ConnectionsView: View {
    @ObservedObject var model: ConnectionsModel
    let preview: (AgentSource) -> Void
    private let mint = Color(red: 0.62, green: 0.91, blue: 0.77)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "bell.badge.fill").foregroundStyle(mint)
                Text("Turnbell").font(.system(size: 14, weight: .semibold))
            }
            .padding(.bottom, 19)
            Text("Connections").font(.system(size: 29, weight: .semibold))
            Text("Choose which agents can ring your notch.")
                .font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 5)
            VStack(spacing: 0) {
                row(.codex)
                Divider()
                row(.claude)
            }
            .padding(.horizontal, 14)
            .background(RoundedRectangle(cornerRadius: 13).fill(.white.opacity(0.055)))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.07)))
            .padding(.vertical, 17)

            if let error = (model.errors[.codex] ?? model.errors[.claude]) {
                ScrollView { Text(error).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                    .font(.caption).foregroundStyle(.orange)
            } else if model.installed[.codex] == true {
                Text("In Codex, open Settings → Hooks (or /hooks in the CLI) and trust Turnbell’s Stop hook. Then start a new turn.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Turnbell keeps the last 40 completions on this Mac. Your prompts and replies stay out of its history.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Divider()
            HStack {
                Button { preview(.codex) } label: { Label("Preview reminder", systemImage: "play.fill") }
                    .controlSize(.regular)
                Spacer()
                Link("Hook guide", destination: URL(string: "https://github.com/g4nesh/turnbell#connections")!)
                    .font(.callout)
            }.padding(.top, 13)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24).padding(.top, 40).padding(.bottom, 22)
        .frame(width: 420, height: 440)
        .background(Color(red: 0.075, green: 0.082, blue: 0.082))
        .preferredColorScheme(.dark)
    }

    private func row(_ source: AgentSource) -> some View {
        let connected = model.installed[source] == true
        let busy = model.working.contains(source)
        return HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 9)
                    .fill((source == .codex ? mint : .orange).opacity(0.12))
                Image(systemName: source == .codex ? "terminal" : "sun.max")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(source == .codex ? mint : .orange)
            }.frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(source == .codex ? "Codex" : "Claude Code").fontWeight(.semibold)
                Text(connected ? "Stop hook installed" : "Local agent turns")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(connected ? "Disconnect" : "Connect") {
                model.run(connected ? .remove : .install, for: source)
            }
            .disabled(busy || model.installed[source] == nil)
        }.padding(.vertical, 12)
    }
}
