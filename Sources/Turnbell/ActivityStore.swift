import Darwin
import Foundation
import os

/// A running turn reported by the provider's lifecycle hooks. The bridge deliberately
/// decodes only the tool name and stores a local category instead of tool arguments.
struct ActivitySession: Identifiable, Codable, Equatable {
    let id: UUID
    let source: AgentSource
    let project: String
    let sessionID: String
    let startedAt: Date
    var lastTool: String? = nil
    var updatedAt: Date? = nil
}

struct ActivityStore {
    static let maximumSilence: TimeInterval = 60 * 60
    let directory: URL
    var activityDirectory: URL { directory.appendingPathComponent("Activity", isDirectory: true) }

    static var applicationStore: Self {
        Self(directory: CompletionStore.applicationStore.inbox.deletingLastPathComponent())
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: activityDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    func activeSessions(now: Date = Date()) throws -> [ActivitySession] {
        try prepare()
        let fd = open(directory.appendingPathComponent(".activity-lock").path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let urls = try FileManager.default.contentsOfDirectory(at: activityDirectory,
            includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        var active: [ActivitySession] = []
        for url in urls where url.pathExtension == "json" {
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  let info = try? url.resourceValues(forKeys: keys),
                  info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= 16_384,
                  let data = try? Data(contentsOf: url),
                  let item = try? JSONDecoder().decode(ActivitySession.self, from: data),
                  item.id == id, !item.sessionID.isEmpty, !item.project.isEmpty else { continue }
            let lastSignal = item.updatedAt ?? item.startedAt
            if now.timeIntervalSince(lastSignal) >= Self.maximumSilence {
                // The hook process shares this lock. A new prompt cannot replace the
                // expired record between our timestamp check and this removal.
                try FileManager.default.removeItem(at: url)
            } else {
                active.append(item)
            }
        }
        return active.sorted { ($0.startedAt, $0.id.uuidString) > ($1.startedAt, $1.id.uuidString) }
    }
}

final class ActivityMonitor {
    private let queue = DispatchQueue(label: "local.notch.activity", qos: .utility)
    private let store: ActivityStore
    private let receive: ([ActivitySession]) -> Void
    private var watcher: DispatchSourceFileSystemObject?
    private var nextCheck: DispatchWorkItem?
    private var last: [ActivitySession]?
    private let log = Logger(subsystem: "com.g4nesh.Turnbell", category: "Activity")

    init(store: ActivityStore, receive: @escaping ([ActivitySession]) -> Void) {
        self.store = store
        self.receive = receive
    }

    func start() { queue.async { [self] in refresh() } }

    private func refresh() {
        nextCheck?.cancel()
        nextCheck = nil
        do {
            if watcher == nil {
                try store.prepare()
                let fd = open(store.activityDirectory.path, O_EVTONLY | O_CLOEXEC)
                guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                    eventMask: [.write, .delete, .rename, .revoke], queue: queue)
                source.setCancelHandler { close(fd) }
                source.setEventHandler { [weak self] in
                    guard let self else { return }
                    if let mask = self.watcher?.data, !mask.intersection([.delete, .rename, .revoke]).isEmpty {
                        self.watcher?.cancel()
                        self.watcher = nil
                    }
                    self.refresh()
                }
                watcher = source
                source.activate()
            }
            let active = try store.activeSessions()
            if last != active {
                last = active
                receive(active)
            }
            // A process crash can skip the final hook. Expire silent records even if
            // nothing else writes to this directory, without polling while idle.
            if let oldest = active.map({ $0.updatedAt ?? $0.startedAt }).min() {
                schedule(after: max(0.05, oldest.addingTimeInterval(ActivityStore.maximumSilence).timeIntervalSinceNow))
            }
        } catch {
            log.error("Unable to read active sessions; retrying.")
            schedule(after: 2)
        }
    }

    private func schedule(after delay: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in self?.refresh() }
        nextCheck = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    deinit {
        nextCheck?.cancel()
        watcher?.cancel()
    }
}
