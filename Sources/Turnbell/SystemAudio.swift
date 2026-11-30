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

/// Observe output activity and controls through the hardware abstraction layer. No audio samples are read.
@MainActor
final class SystemAudio: ObservableObject {
    static let shared = SystemAudio()
    @Published private(set) var isPlaying = false
    @Published private(set) var outputPlayers = Set<MediaPlayer>()
    @Published private(set) var outputApps: [AppAudioSource] = []
    @Published private(set) var browserConnected = false
    @Published private(set) var hasOtherOutput = false
    @Published private(set) var outputName = "Audio output"
    @Published private(set) var volume: Float?
    @Published private(set) var isMuted: Bool?
    @Published private(set) var hasOutput = false

    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var volumeAddress: AudioObjectPropertyAddress?
    private var muteAddress: AudioObjectPropertyAddress?
    private var previousVolume: Float = 0.4
    private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    private var reconcile: Timer?
    private(set) var activeOutputObjects: [AudioObjectID] = []
    private var lastScan: TimeInterval = 0
    private var appCache: [AudioObjectID: AppAudioSource] = [:]

    private var browserMonitor: BrowserPlaybackMonitor?
    private var browserState = BrowserPlaybackState()
    private var browserFilter = BrowserOutputFilter()

    init(observe: Bool = true) {
        guard observe else { return }
        configure()
        let monitor = BrowserPlaybackMonitor { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                self.browserState = state
                let connected = state.regularChromeConnected
                if self.browserConnected != connected { self.browserConnected = connected }
                self.refresh()
            }
        }
        browserMonitor = monitor
        monitor.start()
    }

    deinit {
        reconcile?.invalidate()
        for (object, var address, listener) in listeners {
            AudioObjectRemovePropertyListenerBlock(object, &address, .main, listener)
        }
    }

    private func configure() {
        appCache.removeAll()
        for (object, var address, listener) in listeners {
            AudioObjectRemovePropertyListenerBlock(object, &address, .main, listener)
        }
        listeners.removeAll()
        let output = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        let next = scalar(system, output, default: UInt32(kAudioObjectUnknown))
        if device != next { previousVolume = 0.4 }
        device = next
        hasOutput = next != kAudioObjectUnknown
        listen(system, output, reconfigure: true)
        volumeAddress = nil
        muteAddress = nil
        if hasOutput {
            var nameAddress = Self.address(kAudioObjectPropertyName)
            var name: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout.size(ofValue: name))
            if AudioObjectGetPropertyData(device, &nameAddress, 0, nil, &size, &name) == noErr, let name {
                outputName = name.takeRetainedValue() as String
            } else { outputName = "Audio output" }
            listen(device, nameAddress, reconfigure: true)
            listen(device, Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere))
            volumeAddress = [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar]
                .map { Self.address($0, output: true) }.first { isSettable(device, $0) }
            if let volumeAddress { listen(device, volumeAddress) }
            let mute = Self.address(kAudioDevicePropertyMute, output: true)
            if isSettable(device, mute) { muteAddress = mute; listen(device, mute) }
        } else { outputName = "No audio output" }
        if #available(macOS 14.2, *) {
            listen(system, Self.address(kAudioHardwarePropertyProcessObjectList), reconfigure: true)
            for process in audioProcesses() {
                listen(process, Self.address(kAudioProcessPropertyIsRunningOutput))
                listen(process, Self.address(kAudioProcessPropertyIsRunning))
            }
        }
        refresh()
    }

    // Some devices omit the per-process stop notification. While audio is playing,
    // check just the running bits of the streams we last saw, without resolving apps
    // or walking every device on each tick. A full scan also recovers missed starts.
    private func scheduleReconciliation() {
        let active = !activeOutputObjects.isEmpty
        let interval: TimeInterval = active ? 0.1 : 1.5
        guard reconcile?.timeInterval != interval else { return }
        reconcile?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcileOutput() }
        }
        timer.tolerance = active ? 0.01 : 0.3
        timer.fireDate = Date(timeIntervalSinceNow: interval)
        RunLoop.main.add(timer, forMode: .common)
        reconcile = timer
    }

    private func reconcileOutput() {
        if !activeOutputObjects.isEmpty && ProcessInfo.processInfo.systemUptime - lastScan < 1.5 {
            let property: AudioObjectPropertyAddress
            if #available(macOS 14.2, *) { property = Self.address(kAudioProcessPropertyIsRunningOutput) }
            else { property = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere) }
            guard activeOutputObjects.contains(where: { scalar($0, property, default: UInt32(0)) == 0 }) else { return }
        }
        refresh()
    }

    private func refresh() {
        lastScan = ProcessInfo.processInfo.systemUptime
        activeOutputObjects.removeAll(keepingCapacity: true)
        let level = volumeAddress.map { min(1, max(0, scalar(device, $0, default: Float(0)))) }
        let muted = muteAddress.map { scalar(device, $0, default: UInt32(0)) != 0 } ?? level.map { $0 == 0 }
        if volume != level { volume = level }
        if isMuted != muted { isMuted = muted }
        var players = Set<MediaPlayer>()
        var apps: [String: AppAudioSource] = [:]
        var other = false
        let now = Date().timeIntervalSince1970
        if #available(macOS 14.2, *) {
            let running = Self.address(kAudioProcessPropertyIsRunningOutput)
            for process in audioProcesses() where scalar(process, running, default: UInt32(0)) != 0 {
                activeOutputObjects.append(process)
                let id = bundleID(of: process)
                if let player = MediaPlayer.audioSource(bundleID: id) {
                    players.insert(player)
                    continue
                }
                let app = appCache[process] ?? AppAudioSource.resolve(bundleID: id,
                    pid: scalar(process, Self.address(kAudioProcessPropertyPID), default: Int32(0)))
                if let app { appCache[process] = app }
                if let browser = app?.browser, browserFilter.suppress(process, owner: browser, state: browserState, now: now) {
                    continue
                }
                if let player = MediaPlayer.audioSource(bundleID: app?.bundleID) {
                    players.insert(player)
                } else {
                    other = true
                    if let app { apps[app.bundleID] = app }
                }
            }
        } else {
            other = hasOutput && scalar(device, Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere), default: UInt32(0)) != 0
            if other { activeOutputObjects.append(device) }
        }
        browserFilter.retain(running: activeOutputObjects)
        if outputPlayers != players { outputPlayers = players }
        // Newly active apps take the compact wing first. Reconciliation keeps that order stable.
        let continuing = outputApps.compactMap { apps.removeValue(forKey: $0.bundleID) }
        let ordered = apps.values.sorted { $0.bundleID < $1.bundleID } + continuing
        if outputApps != ordered { outputApps = ordered }
        if hasOtherOutput != other { hasOtherOutput = other }
        let playing = other || !players.isEmpty
        if isPlaying != playing { isPlaying = playing }
        scheduleReconciliation()
    }

    @available(macOS 14.2, *)
    private func bundleID(of process: AudioObjectID) -> String? {
        var address = Self.address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static private func address(_ selector: AudioObjectPropertySelector, output: Bool = false) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: output ? kAudioDevicePropertyScopeOutput : kAudioObjectPropertyScopeGlobal,
              mElement: kAudioObjectPropertyElementMain)
    }

    private func scalar<T: Numeric>(_ id: AudioObjectID, _ property: AudioObjectPropertyAddress, default fallback: T) -> T {
        var address = property, value = fallback, size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { bytes in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, bytes.baseAddress!)
        }
        return status == noErr ? value : fallback
    }

    @available(macOS 14.2, *)
    private func audioProcesses() -> [AudioObjectID] {
        var address = Self.address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size >= 4 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        let status = ids.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, bytes.baseAddress!)
        }
        return status == noErr ? Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride)) : []
    }

    private func isSettable(_ object: AudioObjectID, _ property: AudioObjectPropertyAddress) -> Bool {
        var address = property, settable = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(object, &address, &settable) == noErr && settable.boolValue
    }

    private func listen(_ object: AudioObjectID, _ property: AudioObjectPropertyAddress, reconfigure: Bool = false) {
        var address = property
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            // Defer registration changes until we are out of the listener being removed.
            if reconfigure { DispatchQueue.main.async { self?.configure() } }
            else { MainActor.assumeIsolated { self?.refresh() } }
        }
        if AudioObjectAddPropertyListenerBlock(object, &address, .main, listener) == noErr {
            listeners.append((object, address, listener))
        }
    }

    func setVolume(_ level: Float) {
        guard var address = volumeAddress else { return }
        var value = min(1, max(0, level))
        if AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout.size(ofValue: value)), &value) == noErr,
           value > 0, isMuted == true, var mute = muteAddress {
            var off: UInt32 = 0
            AudioObjectSetPropertyData(device, &mute, 0, nil, 4, &off)
        }
        refresh()
    }

    func toggleMute() {
        guard let isMuted else { return }
        if var address = muteAddress {
            var value: UInt32 = isMuted ? 0 : 1
            AudioObjectSetPropertyData(device, &address, 0, nil, 4, &value)
            refresh()
        } else if let volume {
            if volume > 0 { previousVolume = volume }
            setVolume(isMuted ? previousVolume : 0)
        }
    }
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
