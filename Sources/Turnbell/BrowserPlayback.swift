import Darwin
import Foundation
import NotchCore

struct BrowserPlaybackReport: Codable {
    var version: Int
    var youtubePlaying: Bool
    var otherAudible: Bool
    var lastYouTubeStop: Double?
    var youtubeTabs: Int
    var updatedAt: Double
    var browserBundleID: String?
    var browserPID: pid_t?
}

struct BrowserTransport: Equatable {
    var playing = false
    var lastStop: Double?
}

// One native host per connected Chrome profile. Positive playback in any connected
// profile takes precedence over a pause in another profile of the same browser.
struct BrowserPlaybackState: Equatable {
    var instances: [ChromeInstance: BrowserTransport] = [:]
    var regularChromeConnected: Bool { instances.keys.contains { $0.bundle == "com.google.chrome" } }

    mutating func add(_ report: BrowserPlaybackReport) {
        guard let owner = ChromeInstance(bundleID: report.browserBundleID, pid: report.browserPID) else { return }
        var transport = instances[owner] ?? BrowserTransport()
        transport.playing = transport.playing || report.youtubePlaying || report.otherAudible
        if let stop = report.lastYouTubeStop, stop <= report.updatedAt + 2, stop > (transport.lastStop ?? 0) {
            transport.lastStop = stop
        }
        instances[owner] = transport
    }
}

struct BrowserOutputFilter {
    private struct Stream {
        let started: Double
        let owner: ChromeInstance
        var suppressedAfter: Double?
    }
    private var streams: [UInt32: Stream] = [:]
    private var initialScan = true

    mutating func suppress(_ id: UInt32, owner: ChromeInstance, state: BrowserPlaybackState, now: Double) -> Bool {
        var stream = streams[id].flatMap { $0.owner == owner ? $0 : nil } ?? Stream(started: initialScan ? 0 : now, owner: owner)
        // Attribute only the running stream that contained the reported stop. A
        // later HAL stream may belong to a different tab or an unconnected profile.
        if let transport = state.instances[owner], !transport.playing, let stop = transport.lastStop,
           stream.suppressedAfter == stop || (stop >= stream.started - 0.25 && now - stop <= 15) {
            stream.suppressedAfter = stop
        } else {
            stream.suppressedAfter = nil
        }
        streams[id] = stream
        return stream.suppressedAfter != nil
    }

    mutating func retain(running: [UInt32]) {
        initialScan = false
        streams = streams.filter { running.contains($0.key) }
    }
}

final class BrowserPlaybackMonitor {
    static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Turnbell/BrowserPlayback", isDirectory: true)
    static let lifetime: TimeInterval = 12

    private let folder: URL
    private let queue = DispatchQueue(label: "local.notch.browser-playback", qos: .userInitiated)
    private let receive: (BrowserPlaybackState) -> Void
    private var source: DispatchSourceFileSystemObject?
    private var check: DispatchWorkItem?
    private var last = BrowserPlaybackState()

    init(folder: URL = directory, receive: @escaping (BrowserPlaybackState) -> Void) {
        self.folder = folder
        self.receive = receive
    }

    func start() { queue.async { [weak self] in self?.scan() } }

    private func scan() {
        check?.cancel()
        check = nil
        var state = BrowserPlaybackState()
        var nextCheck: TimeInterval?
        do {
            if source == nil { try watchDirectory() }
            let now = Date().timeIntervalSince1970
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
            let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                                   options: [.skipsHiddenFiles])
            for url in urls where url.pathExtension == "json" {
                guard let pid = pid_t(url.deletingPathExtension().lastPathComponent), pid > 0, kill(pid, 0) == 0,
                      let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true,
                      info.isSymbolicLink != true, let size = info.fileSize, size > 0 && size <= 4096,
                      let data = try? Data(contentsOf: url), let report = try? JSONDecoder().decode(BrowserPlaybackReport.self, from: data),
                      report.version == 1, report.youtubeTabs >= 0, report.updatedAt <= now + 2,
                      now - report.updatedAt < Self.lifetime else { continue }
                state.add(report)
                let remaining = report.updatedAt + Self.lifetime - now
                nextCheck = min(nextCheck ?? remaining, remaining)
            }
        } catch {
            source?.cancel()
            source = nil
            nextCheck = 2
        }
        if state != last {
            last = state
            receive(state)
        }
        if let nextCheck {
            let task = DispatchWorkItem { [weak self] in self?.scan() }
            check = task
            queue.asyncAfter(deadline: .now() + max(0.05, nextCheck), execute: task)
        }
    }

    private func watchDirectory() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let fd = open(folder.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .revoke], queue: queue)
        watcher.setCancelHandler { close(fd) }
        watcher.setEventHandler { [weak self] in
            guard let self else { return }
            if self.source?.data.intersection([.delete, .rename, .revoke]).isEmpty == false {
                self.source?.cancel()
                self.source = nil
            }
            self.scan()
        }
        source = watcher
        watcher.activate()
    }

    deinit {
        check?.cancel()
        source?.cancel()
    }
}
