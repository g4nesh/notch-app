import AudioToolbox
import CoreAudio
import NotchCore
import SwiftUI

/// The visible application that owns an output stream, including streams opened by nested helpers.
struct AppAudioSource: Equatable, Identifiable {
    let bundleID: String
    let name: String
    let url: URL
    var browser: ChromeInstance?
    var id: String { bundleID }

    static func outerApplication(at path: URL?) -> URL? {
        guard var current = path, current.isFileURL else { return nil }
        var owner: URL?
        while current.path.count > 1 {
            if current.pathExtension.lowercased() == "app" { owner = current }
            current.deleteLastPathComponent()
        }
        return owner
    }

    static func resolve(bundleID: String?, pid: pid_t) -> Self? {
        let running = pid > 0 ? NSRunningApplication(processIdentifier: pid) : nil
        var path = running?.bundleURL ?? running?.executableURL
        if path == nil, pid > 0 {
            // Non-GUI audio services (including Chromium utility processes) may have no NSRunningApplication.
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
                path = URL(fileURLWithPath: String(cString: buffer))
            }
        }
        let installed = outerApplication(at: path) ?? bundleID.flatMap {
            outerApplication(at: NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0))
        }
        guard let url = installed, let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return nil }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ??
                   bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ??
                   url.deletingPathExtension().lastPathComponent
        return .init(bundleID: id, name: name, url: url,
                     browser: ChromeInstance.supports(id) ? ChromeInstance.owning(pid) : nil)
    }
}

/// UI-facing state is replaced as one snapshot. HAL and driver calls stay on the audio queue.
@MainActor
final class SystemAudio: ObservableObject {
    static let shared = SystemAudio()
    @Published private(set) var state = AudioSnapshot()

    var isPlaying: Bool { state.hasOtherOutput || !state.outputPlayers.isEmpty }
    var outputPlayers: Set<MediaPlayer> { state.outputPlayers }
    var outputApps: [AppAudioSource] { state.outputApps }
    var browserConnected: Bool { state.browserConnected }
    var hasOtherOutput: Bool { state.hasOtherOutput }
    var outputName: String { state.outputName }
    var volume: Float? { state.volume }
    var isMuted: Bool? { state.isMuted }
    var hasOutput: Bool { state.device != kAudioObjectUnknown }
    var activeOutputObjects: [AudioObjectID] { state.activeOutputObjects }

    private let queue: DispatchQueue
    private var hardware: AudioHardwareMonitor?
    private var generation = 0

    init(observe: Bool = true, queue: DispatchQueue = DispatchQueue(label: "local.notch.audio", qos: .userInitiated)) {
        self.queue = queue
        if observe { resume() }
    }

    func resume() {
        guard hardware == nil else { return }
        generation &+= 1
        let epoch = generation
        let monitor = AudioHardwareMonitor(queue: queue) { [weak self] snapshot in
            DispatchQueue.main.async {
                guard let self, self.generation == epoch, self.state != snapshot else { return }
                self.state = snapshot
            }
        }
        hardware = monitor
        monitor.start()
    }

    func suspend() {
        guard let hardware else { return }
        generation &+= 1
        self.hardware = nil
        hardware.stop()
        if state != AudioSnapshot() { state = AudioSnapshot() }
    }

    deinit { hardware?.stop() }

    func setVolume(_ level: Float) { hardware?.setVolume(level, for: state.device) }
    func toggleMute() { hardware?.toggleMute(for: state.device) }
}

struct SystemSoundControls: View {
    @ObservedObject var audio: SystemAudio
    var body: some View {
        HStack(spacing: 10) {
            Button { audio.toggleMute() } label: {
                Image(systemName: audio.isMuted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 24, height: 28)
            }
            .buttonStyle(.plain).disabled(audio.isMuted == nil)
            .help(audio.isMuted == true ? "Unmute output" : "Mute output")
            .accessibilityLabel(audio.isMuted == true ? "Unmute output" : "Mute output")
            Text(audio.outputName).lineLimit(1).truncationMode(.middle)
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            Spacer(minLength: 1)
            if let volume = audio.volume {
                Slider(value: Binding(get: { Double(audio.volume ?? volume) }, set: { audio.setVolume(Float($0)) }), in: 0...1)
                    .frame(minWidth: 60, idealWidth: 80, maxWidth: 100).controlSize(.small)
                    .tint(Color.notchBlue).accessibilityLabel("Output volume")
            }
        }
        .frame(height: 32)
    }
}
