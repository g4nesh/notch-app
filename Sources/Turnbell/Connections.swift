import AppKit
import SwiftUI

@MainActor
final class ConnectionsController {
    private var window: NSWindow?
    private let model = ConnectionsModel()

    func show(preview: @escaping (AgentSource) -> Void) {
        model.preview = preview
        if window == nil {
            let controller = NSHostingController(rootView: ConnectionsView(model: model))
            let panel = NSWindow(contentViewController: controller)
            panel.title = "Activity settings"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.styleMask = [.titled, .closable, .fullSizeContentView]
            panel.isReleasedWhenClosed = false
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.setContentSize(NSSize(width: 470, height: 540))
            panel.center()
            window = panel
        }
        model.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func update(history: [CompletionEvent], active: [ActivitySession], lastHover: Date?, enabled: Bool) {
        for source in AgentSource.allCases {
            let activeTurn = active.filter { $0.source == source }.max { $0.startedAt < $1.startedAt }
            let completed = history.first { $0.source == source }
            if let turn = activeTurn, turn.startedAt > (completed?.finishedAt ?? .distantPast) {
                model.receipts[source] = "Started " + Self.timestamp(turn.startedAt)
            } else if let completed {
                model.receipts[source] = "Finished " + Self.timestamp(completed.finishedAt)
            } else {
                model.receipts[source] = nil
            }
        }
        model.lastHover = lastHover
        model.enabled = enabled
    }

    func acknowledge(_ events: [CompletionEvent]) { model.acknowledge(events) }
    func acknowledgeActivity(_ sessions: [ActivitySession]) { model.acknowledgeActivity(sessions) }
    func runCheck() { model.startCheck() }

    static func timestamp(_ date: Date) -> String {
        date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .standard)
    }
}

@MainActor
private final class ConnectionsModel: ObservableObject {
    @Published var inspections: [AgentSource: HookInspection] = [:]
    @Published var busy = Set<AgentSource>()
    @Published var errors: [AgentSource: String] = [:]
    @Published var trust: TrustReport?
    @Published var receipts: [AgentSource: String] = [:]
    @Published var lastHover: Date?
    @Published var enabled = true
    @Published var checkStatus = "Test starts, tool activity and finishes for both agents."
    @Published var checkInFlight = false
    @Published var checkPassed = false
    @Published var checkFailed = false
    var preview: ((AgentSource) -> Void)?
    private var token: String?
    private enum CheckStage: String {
        case start = "UserPromptSubmit", tool = "PreToolUse", finish = "Stop"
    }
    private var stage: CheckStage = .start
    private var sampleHelper = HookDiagnostics.bundledHelper
    private var activeSampleSources = Set<AgentSource>()
    private var received = Set<AgentSource>()
    private let deliveryQueue = DispatchQueue(label: "local.notch.check.delivery", qos: .userInitiated)
    private var timer: Task<Void, Never>?

    init() {
        if let last = UserDefaults.standard.object(forKey: "lastVerifiedLocalCheck") as? Date {
            checkPassed = true
            checkStatus = "Last successful check · " + ConnectionsController.timestamp(last)
        }
    }

    private func codexBinary() -> URL? {
        let workspace = NSWorkspace.shared
        var choices: [URL] = []
        for id in ["com.openai.codex", "com.openai.chat"] {
            if let app = workspace.urlForApplication(withBundleIdentifier: id) {
                choices.append(app.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"))
                choices.append(app.appendingPathComponent("Contents/Resources/codex"))
            }
        }
        for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            if directory.hasPrefix("/") {
                choices.append(URL(fileURLWithPath: String(directory)).appendingPathComponent("codex"))
            }
        }
        choices.append(contentsOf: ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"].map(URL.init(fileURLWithPath:)))
        return choices.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func refresh() { for source in AgentSource.allCases { run(nil, for: source) } }

    func run(_ action: String?, for source: AgentSource) {
        guard busy.insert(source).inserted else { return }
        errors[source] = nil
        let binary = source == .codex ? codexBinary() : nil
        Task {
            defer { busy.remove(source) }
            do {
                let inspection = try await Task.detached(priority: .userInitiated) {
                    let helper = HookDiagnostics.bundledHelper
                    if let action { _ = try HookDiagnostics.runHelper(helper, action, source) }
                    let data = try HookDiagnostics.runHelper(helper, "inspect", source)
                    return try JSONDecoder().decode(HookInspection.self, from: data)
                }.value
                inspections[source] = inspection
                if source == .codex {
                    trust = nil
                    if let binary, inspection.hasHooks {
                        let expected = inspection.events.filter(\.value).map(\.key)
                        trust = try? await Task.detached(priority: .utility) {
                            try HookDiagnostics.codexTrust(binary, expected: expected)
                        }.value
                    }
                }
            } catch {
                errors[source] = error.localizedDescription
                // An old snapshot should not look like a current status after a read failure.
                if action == nil { inspections[source] = nil }
            }
        }
    }

    func startCheck() {
        guard !checkInFlight else { return }
        let next = "notch-check:" + UUID().uuidString
        token = next
        checkInFlight = true
        checkPassed = false
        checkFailed = false
        received.removeAll()
        activeSampleSources.removeAll()
        sampleHelper = HookDiagnostics.deliveryHelper
        sendStage(.start, token: next)
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled, let self, self.token == next else { return }
            self.finishCheck("Timed out. " + self.checkStatus, passed: false)
        }
    }

    private func sendStage(_ next: CheckStage, token: String) {
        stage = next
        switch next {
        case .start: checkStatus = "Waiting for both agents’ start signals."
        case .tool: checkStatus = "Waiting for both agents’ tool signals."
        case .finish: checkStatus = "Waiting for both turns to clear and both finish receipts."
        }
        let helper = sampleHelper
        deliveryQueue.async { [weak self] in
            do {
                for source in AgentSource.allCases {
                    try HookDiagnostics.deliverCheck(source, token: token, event: next.rawValue, helper: helper)
                }
            } catch {
                Task { @MainActor [weak self] in
                    guard let self, self.token == token else { return }
                    self.finishCheck(error.localizedDescription, passed: false)
                }
            }
        }
    }

    func acknowledgeActivity(_ sessions: [ActivitySession]) {
        guard let token else { return }
        let sampleTurns = sessions.filter { $0.sessionID == token }
        activeSampleSources = Set(sampleTurns.map(\.source))
        switch stage {
        case .start:
            if activeSampleSources.count == AgentSource.allCases.count { sendStage(.tool, token: token) }
        case .tool:
            let toolReports = Set(sampleTurns.filter { $0.lastTool != nil }.map(\.source))
            if toolReports.count == AgentSource.allCases.count { sendStage(.finish, token: token) }
        case .finish: checkFinished()
        }
    }

    func acknowledge(_ events: [CompletionEvent]) {
        guard let token else { return }
        for event in events where event.sessionID == token { received.insert(event.source) }
        checkFinished()
    }

    private func checkFinished() {
        guard stage == .finish, received.count == AgentSource.allCases.count, activeSampleSources.isEmpty else { return }
        let verified = Date()
        UserDefaults.standard.set(verified, forKey: "lastVerifiedLocalCheck")
        let mode = sampleHelper == HookDiagnostics.installedHelper ? "Installed helper" : "Bundled helper"
        finishCheck("Last successful check · " + mode + " · " + ConnectionsController.timestamp(verified), passed: true)
        preview?(.codex)
    }

    private func finishCheck(_ message: String, passed: Bool) {
        timer?.cancel()
        timer = nil
        if !passed, let token {
            // Queue cleanup behind in-flight writes. It is scoped to this sample's nonce.
            let helper = sampleHelper
            deliveryQueue.async {
                for source in AgentSource.allCases {
                    try? HookDiagnostics.deliverCheck(source, token: token, event: "Stop", helper: helper)
                }
            }
        }
        token = nil
        checkInFlight = false
        checkPassed = passed
        checkFailed = !passed
        checkStatus = message
    }

    func state(_ source: AgentSource) -> (String, Color) {
        guard let scan = inspections[source] else {
            return busy.contains(source) ? ("Checking…", .secondary) : ("Unavailable", .orange)
        }
        guard scan.hasHooks else { return ("Disconnected", .secondary) }
        guard scan.isComplete else { return ("Setup incomplete", .orange) }
        if source == .codex {
            guard let trust else { return (busy.contains(source) ? "Checking trust…" : "Trust unknown", .orange) }
            if !trust.unapproved.isEmpty { return ("Needs approval", .orange) }
            if !trust.disabled.isEmpty { return ("Hooks disabled", .orange) }
            if !trust.undiscovered.isEmpty { return ("Hook unavailable", .orange) }
            return ("Hooks trusted", .mint)
        }
        return ("Hooks installed", .mint)
    }

    func detail(_ source: AgentSource) -> String? {
        if let error = errors[source] { return error }
        guard let inspection = inspections[source], inspection.hasHooks else { return nil }
        if !inspection.helper { return "Repair the connection to restore the hook helper." }
        if !inspection.missing.isEmpty { return "Missing " + inspection.missing.joined(separator: ", ") + "." }
        guard source == .codex else { return nil }
        guard let trust else { return busy.contains(source) ? nil : "Check trust in Codex Settings → Hooks." }
        if !trust.unapproved.isEmpty {
            return "Approve " + trust.unapproved.joined(separator: ", ") + " in Codex Settings → Hooks."
        }
        if !trust.disabled.isEmpty { return "Enable " + trust.disabled.joined(separator: ", ") + " in Codex." }
        if !trust.undiscovered.isEmpty {
            return "Codex did not load " + trust.undiscovered.joined(separator: ", ") + "."
        }
        return nil
    }
}

@MainActor
private struct ConnectionsView: View {
    @ObservedObject var model: ConnectionsModel
    private let mint = Color(red: 0.62, green: 0.89, blue: 0.80)
    private let muted = Color(white: 0.65)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Activity settings").font(.system(size: 25, weight: .semibold))
                    Text("Local agents and notch verification").font(.callout).foregroundStyle(muted)
                }
                Spacer()
                Button(action: model.refresh) {
                    Image(systemName: "arrow.clockwise").frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .disabled(!model.busy.isEmpty)
                .help("Refresh hook status")
                .accessibilityLabel("Refresh hook status")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    sectionTitle("Connections")
                    VStack(spacing: 0) {
                        providerRow(.codex)
                        Divider()
                        providerRow(.claude)
                    }.modifier(PanelCard())
                    sectionTitle("Local verification")
                    VStack(alignment: .leading, spacing: 11) {
                        HStack(spacing: 10) {
                            Image(systemName: "cursorarrow").frame(width: 23)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Pointer at the notch").fontWeight(.medium)
                                Text(hoverHint).font(.caption).foregroundStyle(muted)
                            }
                            Spacer()
                            if model.lastHover != nil && model.enabled {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(mint)
                            }
                        }
                        Divider()
                        HStack(spacing: 10) {
                            Image(systemName: model.checkPassed ? "checkmark.circle.fill" : "waveform.path.ecg")
                                .foregroundStyle(model.checkFailed ? Color.orange : model.checkPassed ? mint : .white)
                                .frame(width: 23)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Agent event delivery").fontWeight(.medium)
                                Text(model.checkStatus).font(.caption).foregroundStyle(model.checkFailed ? .orange : muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 6)
                            Button(model.checkInFlight ? "Checking…" : "Run check", action: model.startCheck)
                                .disabled(model.checkInFlight)
                        }
                    }
                    .padding(14)
                    .modifier(PanelCard())
                }
                .padding(.trailing, 1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.white)
        .padding(.horizontal, 24).padding(.top, 37).padding(.bottom, 17)
        .frame(width: 470, height: 540)
        .background(LinearGradient(colors: [Color(red: 0.095, green: 0.108, blue: 0.118),
                                          Color(red: 0.054, green: 0.061, blue: 0.071)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .preferredColorScheme(.dark)
    }

    private var hoverHint: String {
        if !model.enabled { return "Enable the notch from its menu to test hover." }
        if let date = model.lastHover { return "Detected · " + ConnectionsController.timestamp(date) }
        return "Move the pointer into the notch to test it."
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(muted)
    }

    private func providerRow(_ source: AgentSource) -> some View {
        let scan = model.inspections[source]
        let state = model.state(source)
        let action = scan?.hasHooks == true ? (scan?.isComplete == true ? "Disconnect" : "Repair") : "Connect"
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 11) {
                Image(systemName: source == .codex ? "terminal" : "sun.max.fill")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 35, height: 35)
                    .foregroundStyle(source == .codex ? mint : .orange)
                    .background(RoundedRectangle(cornerRadius: 10).fill((source == .codex ? mint : .orange).opacity(0.10)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(source == .codex ? "Codex" : "Claude Code").font(.system(size: 15, weight: .semibold))
                    HStack(spacing: 5) {
                        Circle().fill(state.1).frame(width: 6, height: 6)
                        Text(state.0).font(.caption).foregroundStyle(muted)
                    }
                }
                Spacer()
                if action == "Repair" {
                    Menu("Repair") {
                        Button("Restore missing hooks") { model.run("install", for: source) }
                        Button("Disconnect") { model.run("remove", for: source) }
                    }.fixedSize()
                } else {
                    Button(action) { model.run(action == "Disconnect" ? "remove" : "install", for: source) }
                        .disabled(scan == nil)
                }
            }
            .disabled(model.busy.contains(source))
            if let detail = model.detail(source) {
                Text(detail).foregroundStyle(Color(red: 0.96, green: 0.80, blue: 0.57))
                    .font(.caption).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Text(model.receipts[source] ?? "No live turn received yet")
                .font(.caption).foregroundStyle(muted)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }
}

private struct PanelCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 13).fill(.white.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.075)))
    }
}
