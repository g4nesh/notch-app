import AppKit
import SwiftUI

@MainActor
final class ConnectionsController {
    private var window: NSWindow?
    private let model = ConnectionsModel()
    private let theme: NotchTheme

    init(theme: NotchTheme? = nil) {
        self.theme = theme ?? .shared
    }

    var onCodexConnection: ((Bool) -> Void)? {
        didSet { model.onCodexConnection = onCodexConnection }
    }

    func codexStatus(enabled: Bool, available: Bool?) {
        if model.codexEnabled != enabled { model.codexEnabled = enabled }
        if model.codexAvailable != available { model.codexAvailable = available }
    }

    func show(preview: @escaping (AgentSource) -> Void) {
        model.preview = preview
        if window == nil {
            let controller = NSHostingController(rootView: ConnectionsView(model: model, theme: theme).notchTheme(theme))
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
        if let window, let frame = Self.recoveredFrame(window.frame, screens: NSScreen.screens.map(\.visibleFrame),
                                                       preferred: NSScreen.main?.visibleFrame) {
            window.setFrame(frame, display: false)
        }
        model.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // A saved window can sit entirely on a display that was removed while the lid was closed.
    // Leave a user-positioned window alone if its title bar is still reachable.
    static func recoveredFrame(_ frame: CGRect, screens: [CGRect], preferred: CGRect?) -> CGRect? {
        let title = CGRect(x: frame.minX, y: frame.maxY - 24, width: frame.width, height: 24)
        guard !screens.contains(where: {
            let overlap = $0.intersection(title)
            return overlap.width >= 80 && overlap.height >= 12
        }), let target = preferred ?? screens.first else { return nil }
        let left = max(target.minX, target.midX - frame.width / 2)
        let top = min(target.maxY, target.midY + frame.height / 2)
        return CGRect(x: left, y: top - frame.height, width: frame.width, height: frame.height)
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
    @Published var codexEnabled = true
    @Published var codexAvailable: Bool?
    var onCodexConnection: ((Bool) -> Void)?

    func toggleCodex() {
        let next = !codexEnabled
        onCodexConnection?(next)
        if !next && inspections[.codex]?.hasHooks == true { run("remove", for: .codex) }
    }
    @Published var receipts: [AgentSource: String] = [:]
    @Published var lastHover: Date?
    @Published var enabled = true
    @Published var checkStatus = "Test the local helper with sample agent events."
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

    func refresh() { for source in AgentSource.allCases { run(nil, for: source) } }

    func run(_ action: String?, for source: AgentSource) {
        guard busy.insert(source).inserted else { return }
        errors[source] = nil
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
                    if inspection.hasHooks, codexEnabled, codexAvailable == false {
                        let expected = inspection.events.filter(\.value).map(\.key)
                        trust = try? await Task.detached(priority: .utility) {
                            guard let binary = AgentReply.executable(for: .codex) else { return nil }
                            return try HookDiagnostics.codexTrust(binary, expected: expected)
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
        for event in events where event.sessionID == token {
            guard event.summary == "Result received.", event.workingDirectory == "/Local check" else {
                finishCheck("The hook returned an incomplete result. Repair the connection and run the check again.",
                            passed: false)
                return
            }
            received.insert(event.source)
        }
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

    func state(_ source: AgentSource, accent: Color) -> (String, Color) {
        if source == .codex {
            if !codexEnabled { return ("Disconnected", .secondary) }
            if codexAvailable == true { return ("Reading local sessions", accent) }
            if codexAvailable == nil { return ("Looking for local sessions…", .secondary) }
            if let trust, trust.unapproved.isEmpty, trust.disabled.isEmpty, trust.undiscovered.isEmpty,
               inspections[source]?.isComplete == true { return ("Receiving hooks", accent) }
            return ("Waiting for local sessions", .secondary)
        }
        guard let scan = inspections[source] else {
            return busy.contains(source) ? ("Checking…", .secondary) : ("Unavailable", .orange)
        }
        guard scan.hasHooks else { return ("Disconnected", .secondary) }
        guard scan.isComplete else { return ("Setup incomplete", .orange) }
        return ("Hooks installed", accent)
    }

    func detail(_ source: AgentSource) -> String? {
        if let error = errors[source] { return error }
        if source == .codex {
            if !codexEnabled || codexAvailable != false { return nil }
            return "Open a local Codex chat to start receiving its activity."
        }
        guard let inspection = inspections[source], inspection.hasHooks else { return nil }
        if !inspection.helper { return "Repair the connection to restore the hook helper." }
        if inspection.helperCurrent == false { return "Repair the connection to update the local helper." }
        if !inspection.missing.isEmpty { return "Missing " + inspection.missing.joined(separator: ", ") + "." }
        return nil
    }
}

@MainActor
private struct ConnectionsView: View {
    @ObservedObject var model: ConnectionsModel
    @ObservedObject var theme: NotchTheme
    @ObservedObject private var calendar = CalendarIntegration.shared
    @ObservedObject private var notices = DesktopApps.notices
    private var accent: Color { theme.accentColor }
    private let muted = Color(white: 0.65)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Notch settings").font(.system(size: 25, weight: .semibold))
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
                    HStack {
                        sectionTitle("Appearance")
                        Spacer()
                        Button("Reset", action: theme.reset)
                            .buttonStyle(.plain).font(.caption).foregroundStyle(theme.isDefault ? muted : accent)
                            .disabled(theme.isDefault).accessibilityLabel("Reset appearance")
                    }
                    AppearanceSettings(theme: theme)
                    sectionTitle("Apps")
                    VStack(alignment: .leading, spacing: 12) {
                        ChromeYouTubeSettings()
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Calendar").fontWeight(.semibold)
                                Text(calendar.statusText).font(.caption).foregroundStyle(muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if let title = calendar.actionTitle { Button(title) { calendar.connect() } }
                            if calendar.enabled {
                                Button("Disconnect") {
                                    calendar.disconnect()
                                }
                            }
                        }
                        Button("Set up a Google calendar account") { calendar.openGoogleAccounts() }
                            .buttonStyle(.link).font(.caption)
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("App notification banners").fontWeight(.semibold)
                                Text(notices.status).font(.caption).foregroundStyle(muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if !notices.enabled || !notices.hasAccess {
                                Button(notices.enabled ? "Allow access" : "Connect") { notices.connect() }
                            }
                            if notices.enabled { Button("Disconnect") { notices.disconnect() } }
                        }
                        Text("Shows visible banners from Messages, ChatGPT and other apps in the notch.")
                            .font(.caption).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
                        if ChatGPTDot.applicationURL != nil {
                            Divider()
                            DotLinkSettings()
                        }
                    }.padding(14).modifier(PanelCard())
                    sectionTitle("Agents")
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
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(accent)
                            }
                        }
                        Divider()
                        HStack(spacing: 10) {
                            Image(systemName: model.checkPassed ? "checkmark.circle.fill" : "waveform.path.ecg")
                                .foregroundStyle(model.checkFailed ? Color.orange : model.checkPassed ? accent : .white)
                                .frame(width: 23)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Local hook delivery").fontWeight(.medium)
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
        let state = model.state(source, accent: accent)
        let action = scan?.hasHooks == true ? (scan?.isComplete == true ? "Disconnect" : "Repair") : "Connect"
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 11) {
                Image(systemName: source == .codex ? "terminal" : "sun.max.fill")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 35, height: 35)
                    .foregroundStyle(source.notchTint)
                    .background(RoundedRectangle(cornerRadius: 10).fill(source.notchTint.opacity(0.10)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(source == .codex ? "Codex" : "Claude Code").font(.system(size: 15, weight: .semibold))
                    HStack(spacing: 5) {
                        Circle().fill(state.1).frame(width: 6, height: 6)
                        Text(state.0).font(.caption).foregroundStyle(muted)
                    }
                }
                Spacer()
                if source == .codex {
                    Button(model.codexEnabled ? "Disconnect" : "Connect") { model.toggleCodex() }
                } else if action == "Repair" {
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

@MainActor private struct AppearanceSettings: View {
    @ObservedObject var theme: NotchTheme
    private static let presets = [
        (name: "Blue", hex: NotchTheme.defaultHex),
        (name: "Violet", hex: "AA98FF"),
        (name: "Coral", hex: "FF967F"),
        (name: "Amber", hex: "F1C166"),
        (name: "Mint", hex: "78D8B1")
    ]

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text("Accent color").fontWeight(.medium)
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    ForEach(Self.presets, id: \.hex) { preset in
                        let swatch = NotchTheme.color(forHex: preset.hex)
                        let selected = theme.hex == preset.hex
                        Button { theme.pickerColor = swatch } label: {
                            ZStack {
                                Circle().fill(swatch).frame(width: 15, height: 15)
                                if selected { Circle().strokeBorder(.white, lineWidth: 1.5) }
                            }.frame(width: 21, height: 21)
                                .frame(width: 24, height: 26).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help(preset.name)
                        .accessibilityLabel("\(preset.name) accent")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                Divider().frame(height: 16)
                ColorPicker("Custom", selection: $theme.pickerColor, supportsOpacity: false)
                    .fixedSize().accessibilityLabel("Custom accent color")
            }
            Divider()
            HStack(spacing: 8) {
                PlaybackBars(playing: true).frame(width: 18, height: 18).accessibilityHidden(true)
                Text("Animate playback bars")
                Spacer()
                Toggle("Animate playback bars", isOn: $theme.animatePlayback)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
        }.padding(.horizontal, 14).padding(.vertical, 10).modifier(PanelCard())
    }
}

private struct PanelCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 13).fill(.white.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.075)))
    }
}

@MainActor private struct DotLinkSettings: View {
    @AppStorage(ChatGPTDot.preferenceKey) private var saved = ""
    @State private var draft = ""
    @State private var invalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ChatGPT Dots").fontWeight(.semibold)
            Text("Paste a ChatGPT Dot link to open it from the notch. Leave this empty to open Dots home.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("ChatGPT Dot link", text: $draft).onSubmit(save)
                Button("Save", action: save).disabled(draft == saved)
            }
            if invalid { Text("Use the conversation link copied from ChatGPT Dots.").font(.caption).foregroundStyle(.orange) }
        }.onAppear { draft = saved }
    }

    private func save() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.isEmpty || ChatGPTDot.conversationURL(from: value) != nil else { invalid = true; return }
        invalid = false
        // Keep only the validated Dot link on this Mac.
        saved = value.isEmpty ? "" : ChatGPTDot.conversationURL(from: value)?.absoluteString ?? ""
        draft = saved
    }
}
