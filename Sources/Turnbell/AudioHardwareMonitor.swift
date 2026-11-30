import AudioListener
import AudioToolbox
import CoreAudio
import Foundation

struct AudioSnapshot: Equatable {
    var device = AudioObjectID(kAudioObjectUnknown)
    var outputName = "Audio output"
    var volume: Float?
    var isMuted: Bool?
    var outputPlayers = Set<MediaPlayer>()
    var outputApps: [AppAudioSource] = []
    var hasOtherOutput = false
    var activeOutputObjects: [AudioObjectID] = []
    var browserConnected = false
}

enum AudioHardwareChange: Int {
    case refresh, topology, serviceReset
}

struct AudioListenerKey: Hashable {
    let object: AudioObjectID
    let selector: AudioObjectPropertySelector
    let scope: AudioObjectPropertyScope
    let element: AudioObjectPropertyElement
    let change: AudioHardwareChange

    init(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ change: AudioHardwareChange = .refresh) {
        self.object = object
        selector = address.mSelector
        scope = address.mScope
        element = address.mElement
        self.change = change
    }

    func observe(on queue: DispatchQueue, _ block: @escaping AudioObjectPropertyListenerBlock) -> (() -> Void)? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        // Swift makes a fresh bridging block when passing the same closure twice.
        // Preserve the block identity required by HAL when removing a listener.
        guard let token = NotchAudioObserve(object, &address, queue, block) else { return nil }
        return { NotchAudioUnobserve(token) }
    }
}

struct AudioListenerRegistry {
    private var entries: [AudioListenerKey: () -> Void] = [:]

    mutating func update(to wanted: Set<AudioListenerKey>, install: (AudioListenerKey) -> (() -> Void)?) {
        for key in entries.keys where !wanted.contains(key) {
            entries.removeValue(forKey: key)?()
        }
        for key in wanted where entries[key] == nil {
            entries[key] = install(key)
        }
    }
}

/// The queue owns the device, listeners, and timer. UI actions never wait for a driver.
final class AudioHardwareMonitor {
    private let queue: DispatchQueue
    private let deliver: (AudioSnapshot) -> Void
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var state = AudioSnapshot()
    private var published: AudioSnapshot?
    private var volumeAddress: AudioObjectPropertyAddress?
    private var muteAddress: AudioObjectPropertyAddress?
    private var previousVolume: Float = 0.4
    private var listeners = AudioListenerRegistry()
    private var serviceGeneration = 0
    private var pendingChange: AudioHardwareChange?
    private var lastTopology: DispatchTime = .now()
    private var lastEventRefresh: DispatchTime = .now()
    // The UI can retire queued work even when a driver call is still blocked.
    private let stopLock = NSLock()
    private var retired = false
    private var stopped: Bool { stopLock.withLock { retired } }
    private var reconcile: DispatchSourceTimer?
    private var reconcileInterval: TimeInterval = 0
    private var lastScan: TimeInterval = 0
    private var appCache: [AudioObjectID: AppAudioSource] = [:]
    private var browserMonitor: BrowserPlaybackMonitor?
    private var browserState = BrowserPlaybackState()
    private var browserFilter = BrowserOutputFilter()

    init(queue: DispatchQueue, deliver: @escaping (AudioSnapshot) -> Void) {
        self.queue = queue
        self.deliver = deliver
    }

    func start() {
        queue.async {
            guard !self.stopped else { return }
            let monitor = BrowserPlaybackMonitor { [weak self] state in
                self?.queue.async { [weak self] in
                    guard let self, !self.stopped else { return }
                    self.browserState = state
                    self.state.browserConnected = state.regularChromeConnected
                    self.scheduleRefresh()
                }
            }
            self.browserMonitor = monitor
            monitor.start()
            self.configure()
        }
    }

    func stop() {
        stopLock.withLock { retired = true }
        queue.async {
            self.browserMonitor = nil
            self.reconcile?.cancel()
            self.removeListeners()
        }
    }

    private func removeListeners() {
        serviceGeneration &+= 1
        listeners.update(to: [], install: { _ in nil })
    }

    private func configure() {
        guard !stopped else { return }
        lastTopology = .now()
        var wanted = Set<AudioListenerKey>()
        func observe(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ change: AudioHardwareChange = .refresh) {
            wanted.insert(AudioListenerKey(object, address, change))
        }
        observe(system, Self.address(kAudioHardwarePropertyServiceRestarted), .serviceReset)
        let output = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        let next = defaultDevice
        if state.device != next { previousVolume = 0.4 }
        state.device = next
        observe(system, output, .topology)
        volumeAddress = nil
        muteAddress = nil
        if state.device != kAudioObjectUnknown {
            var nameAddress = Self.address(kAudioObjectPropertyName)
            var name: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout.size(ofValue: name))
            if AudioObjectGetPropertyData(state.device, &nameAddress, 0, nil, &size, &name) == noErr, let name {
                state.outputName = name.takeRetainedValue() as String
            } else { state.outputName = "Audio output" }
            observe(state.device, nameAddress, .topology)
            observe(state.device, Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere))
            volumeAddress = [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar]
                .map { Self.address($0, output: true) }.first { isSettable(state.device, $0) }
            if let volumeAddress { observe(state.device, volumeAddress) }
            let mute = Self.address(kAudioDevicePropertyMute, output: true)
            if isSettable(state.device, mute) { muteAddress = mute; observe(state.device, mute) }
        } else { state.outputName = "No audio output" }
        if #available(macOS 14.2, *) {
            observe(system, Self.address(kAudioHardwarePropertyProcessObjectList), .topology)
            let processes = Set(audioProcesses())
            appCache = appCache.filter { processes.contains($0.key) }
            for process in processes {
                observe(process, Self.address(kAudioProcessPropertyIsRunningOutput))
                observe(process, Self.address(kAudioProcessPropertyIsRunning))
            }
        }
        listeners.update(to: wanted, install: addListener)
        refresh()
    }

    // Some devices omit the per-process stop notification. While audio is playing,
    // check just the running bits of the streams we last saw, without resolving apps
    // or walking every device on each tick. A full scan also recovers missed starts.
    private func scheduleReconciliation() {
        let active = !state.activeOutputObjects.isEmpty
        let interval: TimeInterval = active ? 0.1 : 1.5
        guard reconcileInterval != interval else { return }
        reconcile?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(active ? 10 : 150))
        timer.setEventHandler { [weak self] in self?.reconcileOutput() }
        reconcileInterval = interval
        reconcile = timer
        timer.activate()
    }

    private func reconcileOutput() {
        guard !stopped else { return }
        if !state.activeOutputObjects.isEmpty && ProcessInfo.processInfo.systemUptime - lastScan < 1.5 {
            let property: AudioObjectPropertyAddress
            if #available(macOS 14.2, *) { property = Self.address(kAudioProcessPropertyIsRunningOutput) }
            else { property = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere) }
            guard state.activeOutputObjects.contains(where: { scalar($0, property, default: UInt32(0)) == 0 }) else { return }
        }
        // A wake or route loss can drop the default-device notification before HAL is ready.
        if defaultDevice != state.device {
            configure()
        } else {
            refresh()
        }
    }

    private func refresh() {
        lastScan = ProcessInfo.processInfo.systemUptime
        state.activeOutputObjects.removeAll(keepingCapacity: true)
        let level = volumeAddress.map { min(1, max(0, scalar(state.device, $0, default: Float(0)))) }
        let muted = muteAddress.map { scalar(state.device, $0, default: UInt32(0)) != 0 } ?? level.map { $0 == 0 }
        state.volume = level
        state.isMuted = muted
        var players = Set<MediaPlayer>()
        var apps: [String: AppAudioSource] = [:]
        var other = false
        let now = Date().timeIntervalSince1970
        if #available(macOS 14.2, *) {
            let running = Self.address(kAudioProcessPropertyIsRunningOutput)
            for process in audioProcesses() where scalar(process, running, default: UInt32(0)) != 0 {
                state.activeOutputObjects.append(process)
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
            other = state.device != kAudioObjectUnknown && scalar(state.device, Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere), default: UInt32(0)) != 0
            if other { state.activeOutputObjects.append(state.device) }
        }
        browserFilter.retain(running: state.activeOutputObjects)
        state.outputPlayers = players
        // Newly active apps take the compact wing first. Reconciliation keeps that order stable.
        let continuing = state.outputApps.compactMap { apps.removeValue(forKey: $0.bundleID) }
        let ordered = apps.values.sorted { $0.bundleID < $1.bundleID } + continuing
        state.outputApps = ordered
        state.hasOtherOutput = other
        if published != state {
            published = state
            deliver(state)
        }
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

    private func addListener(_ key: AudioListenerKey) -> (() -> Void)? {
        let generation = serviceGeneration
        return key.observe(on: queue) { [weak self] _, _ in
            guard let self, !self.stopped, self.serviceGeneration == generation else { return }
            self.scheduleRefresh(key.change)
        }
    }

    // A route change can notify many processes at once. Keep one pending job and
    // limit repeated topology scans during reconnects; ordinary pause signals stay fast.
    private func scheduleRefresh(_ change: AudioHardwareChange = .refresh) {
        if let pendingChange {
            if change.rawValue > pendingChange.rawValue { self.pendingChange = change }
            return
        }
        pendingChange = change
        let earliest = change == .refresh ? lastEventRefresh + .milliseconds(8) : lastTopology + .milliseconds(100)
        queue.asyncAfter(deadline: earliest) { [weak self] in self?.applyPendingChange() }
    }

    private func applyPendingChange() {
        guard !stopped, let change = pendingChange else { return }
        if change != .refresh, DispatchTime.now() < lastTopology + .milliseconds(100) {
            queue.asyncAfter(deadline: lastTopology + .milliseconds(100)) { [weak self] in self?.applyPendingChange() }
            return
        }
        pendingChange = nil
        lastEventRefresh = .now()
        if change == .serviceReset {
            removeListeners()
            appCache.removeAll()
            browserFilter = BrowserOutputFilter()
        }
        if change == .refresh { refresh() } else { configure() }
    }

    private var defaultDevice: AudioObjectID {
        scalar(system, Self.address(kAudioHardwarePropertyDefaultOutputDevice), default: UInt32(kAudioObjectUnknown))
    }

    func setVolume(_ level: Float, for output: AudioObjectID) {
        queue.async {
            guard !self.stopped, output != kAudioObjectUnknown, self.state.device == output, self.defaultDevice == output else { return }
            self.setVolume(level)
        }
    }

    func toggleMute(for output: AudioObjectID) {
        queue.async {
            guard !self.stopped, output != kAudioObjectUnknown, self.state.device == output, self.defaultDevice == output else { return }
            self.toggleMute()
        }
    }

    private func setVolume(_ level: Float) {
        guard var address = volumeAddress else { return }
        var value = min(1, max(0, level))
        if AudioObjectSetPropertyData(state.device, &address, 0, nil, UInt32(MemoryLayout.size(ofValue: value)), &value) == noErr,
           value > 0, state.isMuted == true, var mute = muteAddress {
            var off: UInt32 = 0
            AudioObjectSetPropertyData(state.device, &mute, 0, nil, 4, &off)
        }
        refresh()
    }

    private func toggleMute() {
        guard let isMuted = state.isMuted else { return }
        if var address = muteAddress {
            var value: UInt32 = isMuted ? 0 : 1
            AudioObjectSetPropertyData(state.device, &address, 0, nil, 4, &value)
            refresh()
        } else if let volume = state.volume {
            if volume > 0 { previousVolume = volume }
            setVolume(isMuted ? previousVolume : 0)
        }
    }
}
