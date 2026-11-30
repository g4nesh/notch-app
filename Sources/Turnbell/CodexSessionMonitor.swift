import CoreServices
import Darwin
import Foundation
import NotchCore
import SQLite3

struct CodexSessionUpdate {
    let active: [ActivitySession]
    let completions: [CompletionEvent]
    let historicalIDs: Set<UUID>
    let available: Bool
}

/// Reads lifecycle events from local Codex rollouts. The command hook and this
/// reader use the same native thread/turn IDs, so either can deliver first.
final class CodexSessionMonitor {
    private let home: URL
    private let folder: URL
    private let receive: (CodexSessionUpdate) -> Void
    private let fileEventsEnabled: Bool
    private let queue = DispatchQueue(label: "local.notch.codex-sessions", qos: .utility)
    private var stream: FSEventStreamRef?
    private var maintenance: DispatchSourceTimer?
    private var started: Date?
    private var logs: [URL: CodexRollout] = [:]
    private var lastActive: [ActivitySession]?
    private var lastAvailable: Bool?
    private var lastDiscovery = Date.distantPast
    private var dayNumber = -1
    private var days: [URL] = []
    private var directorySnapshots: [URL: (stamp: Int64, names: Set<String>)] = [:]

    private final class StreamOwner {
        weak var monitor: CodexSessionMonitor?
        init(_ monitor: CodexSessionMonitor) { self.monitor = monitor }
    }

    static var defaultHome: URL {
        if let path = ProcessInfo.processInfo.environment["CODEX_HOME"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    init(home: URL = CodexSessionMonitor.defaultHome, fileEventsEnabled: Bool = true,
         receive: @escaping (CodexSessionUpdate) -> Void) {
        self.fileEventsEnabled = fileEventsEnabled
        self.home = home
        self.folder = home.appendingPathComponent("sessions", isDirectory: true).resolvingSymlinksInPath()
        self.receive = receive
    }

    func start() {
        queue.async { [self] in
            guard started == nil else { return }
            started = Date()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                if self.lastAvailable != true || access(self.folder.path, F_OK) != 0 || Date().timeIntervalSince(self.lastDiscovery) >= 300 {
                    self.refresh()
                } else {
                    // FSEvents can coalesce writes until Codex closes its writer. A small
                    // stat on known primary files and their day folders sees open writes.
                    var candidates = Set(self.logs.compactMap { $0.value.watchGrowth ? $0.key : nil })
                    candidates.formUnion(self.newRollouts())
                    self.read(candidates)
                }
            }
            // Recovery for a missing sessions folder, a dropped event or a Mac waking up.
            maintenance = timer
            refresh()
            timer.activate()
        }
    }

    func stop() {
        queue.async { [self] in
            started = nil
            if let stream { Self.close(stream) }
            stream = nil
            maintenance?.cancel()
            maintenance = nil
            logs.removeAll()
            directorySnapshots.removeAll()
            lastActive = nil
            lastAvailable = nil
        }
    }

    func rescan() { queue.async { [weak self] in self?.refresh() } }

    private static func close(_ stream: FSEventStreamRef) {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    deinit {
        if let stream { Self.close(stream) }
        maintenance?.cancel()
    }

    private func connect() {
        let owner = Unmanaged.passRetained(StreamOwner(self))
        defer { owner.release() }
        var context = FSEventStreamContext(version: 0, info: owner.toOpaque(), retain: { pointer in
            guard let pointer else { return nil }
            _ = Unmanaged<StreamOwner>.fromOpaque(pointer).retain()
            return pointer
        }, release: { pointer in
            if let pointer { Unmanaged<StreamOwner>.fromOpaque(pointer).release() }
        }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, flags, _ in
            guard let info else { return }
            guard let monitor = Unmanaged<StreamOwner>.fromOpaque(info).takeUnretainedValue().monitor,
                  monitor.started != nil else { return }
            let paths = rawPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            var changed = Set<URL>()
            for i in 0..<count {
                let mask = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
                if flags[i] & mask != 0 { monitor.refresh(); return }
                let path = URL(fileURLWithPath: String(cString: paths[i])).resolvingSymlinksInPath()
                if monitor.isRollout(path) { changed.insert(path) }
            }
            if !changed.isEmpty { monitor.read(changed) }
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, callback, &context, [folder.path] as CFArray,
                                         FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.18, flags) else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else { FSEventStreamInvalidate(s); FSEventStreamRelease(s); return }
        stream = s
    }

    private func refresh() {
        guard started != nil else { return }
        var directory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: folder.path, isDirectory: &directory) && directory.boolValue
        if exists, fileEventsEnabled, stream == nil { connect() }
        if !exists {
            if let stream { Self.close(stream); self.stream = nil }
            logs.removeAll()
        }
        let seconds = exists ? 1 : 3
        maintenance?.schedule(deadline: .now() + .seconds(seconds), repeating: .seconds(seconds), leeway: .milliseconds(120))
        var urls = Set<URL>()
        if exists {
            lastDiscovery = Date()
            urls = newRollouts(bootstrap: logs.isEmpty).union(logs.keys).union(recentPaths())
        }
        read(urls, available: exists)
    }

    private func isRollout(_ url: URL) -> Bool {
        url.path.hasPrefix(folder.path + "/") && url.pathExtension == "jsonl"
            && url.lastPathComponent.hasPrefix("rollout-")
            && UUID(uuidString: String(url.deletingPathExtension().lastPathComponent.suffix(36))) != nil
    }

    private func recentDays() -> [URL] {
        let now = Date()
        let day = Int(now.timeIntervalSince1970 / 86400)
        if day == dayNumber { return days }
        dayNumber = day
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        // Include adjacent UTC dates for installs logging in local time at midnight.
        days = [-1, 0, 1].map { offset in
            let parts = calendar.dateComponents([.year, .month, .day], from: now.addingTimeInterval(Double(offset) * 86400))
            return folder.appendingPathComponent(String(format: "%04d/%02d/%02d", parts.year!, parts.month!, parts.day!))
        }
        directorySnapshots = directorySnapshots.filter { days.contains($0.key) }
        return days
    }

    private func newRollouts(bootstrap: Bool = false) -> Set<URL> {
        var added = Set<URL>()
        for leaf in recentDays() {
            var info = stat()
            guard lstat(leaf.path, &info) == 0 else { directorySnapshots[leaf] = nil; continue }
            let stamp = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
            let previous = directorySnapshots[leaf]
            if previous?.stamp == stamp { continue }
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: leaf.path) else { continue }
            let names = Set(entries.filter { $0.hasPrefix("rollout-") && $0.hasSuffix(".jsonl") })
            directorySnapshots[leaf] = (stamp, names)
            // The initial full discovery already selects the most recent files.
            if bootstrap && previous == nil { continue }
            for name in names.subtracting(previous?.names ?? []) {
                let url = leaf.appendingPathComponent(name)
                if isRollout(url) { added.insert(url) }
            }
        }
        return added
    }

    private func recentPaths() -> Set<URL> {
        // The optional read-only index also finds an older conversation resumed today.
        // Session files remain the source of truth if the index layout changes.
        var urls = Set(indexedPaths().map { $0.resolvingSymlinksInPath() }.filter(isRollout))
        var dated: [(URL, Date)] = []
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isSymbolicLinkKey]
        for leaf in recentDays() {
            let files = (try? FileManager.default.contentsOfDirectory(at: leaf, includingPropertiesForKeys: Array(keys))) ?? []
            for file in files {
                if let attributes = try? file.resourceValues(forKeys: keys), attributes.isSymbolicLink != true,
                   let date = attributes.contentModificationDate {
                    let resolved = file.resolvingSymlinksInPath()
                    if isRollout(resolved) { dated.append((resolved, date)) }
                }
            }
        }
        urls.formUnion(dated.sorted { $0.1 > $1.1 }.prefix(40).map(\.0))
        return urls
    }

    private func indexedPaths() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []
        let versions = files.filter { $0.lastPathComponent.range(of: #"^state_[0-9]+\.sqlite$"#, options: .regularExpression) != nil }
        guard let file = versions.max(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) else { return [] }
        var db: OpaquePointer?
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db); return []
        }
        defer { sqlite3_close(db) }
        let sql = "SELECT rollout_path FROM threads WHERE archived = 0 AND source IN ('vscode','cli','exec','appServer','mcp') AND updated_at >= ? ORDER BY updated_at DESC LIMIT 20"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(Date().addingTimeInterval(-7 * 86400).timeIntervalSince1970))
        var result: [URL] = []
        while sqlite3_step(statement) == SQLITE_ROW, let path = sqlite3_column_text(statement, 0) {
            result.append(URL(fileURLWithPath: String(cString: path)))
        }
        return result
    }

    private func read(_ urls: Set<URL>, available: Bool = true) {
        guard let started else { return }
        let now = Date()
        var completed: [CompletionEvent] = []
        for url in urls {
            var info = stat()
            // URL resource values may be cached on the same URL across timer ticks.
            guard isRollout(url), lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                logs[url] = nil
                continue
            }
            let size = Int(info.st_size)
            if logs[url]?.offset == size { continue }
            var log = logs[url] ?? CodexRollout()
            do {
                let events = try log.read(url: url, folder: folder, size: size)
                completed.append(contentsOf: events)
                logs[url] = log
            } catch { logs[url] = nil }
        }
        if logs.count > 128 {
            for (url, _) in logs.sorted(by: { $0.value.lastRead < $1.value.lastRead }).prefix(logs.count - 128)
                where logs[url]?.activity == nil { logs[url] = nil }
        }
        let active = logs.values.compactMap(\.activity).filter {
            now.timeIntervalSince($0.updatedAt ?? $0.startedAt) < ActivityStore.maximumSilence
        }.sorted { ($0.startedAt, $0.sessionID) > ($1.startedAt, $1.sessionID) }
        let live = completed.filter { $0.finishedAt >= started }
        let history = completed.filter { $0.finishedAt < started && now.timeIntervalSince($0.finishedAt) <= 7 * 86400 }
            .sorted { $0.finishedAt > $1.finishedAt }.prefix(8)
        if active != lastActive || !history.isEmpty || !live.isEmpty || available != lastAvailable {
            lastActive = active
            lastAvailable = available
            receive(.init(active: active, completions: history + live,
                          historicalIDs: Set(history.map(\.id)), available: available))
        }
    }
}

private struct CodexRollout {
    var offset = 0
    var activity: ActivitySession?
    var lastRead = Date.distantPast
    var watchGrowth: Bool { session != nil || offset == 0 }
    private var session: String?
    private var cwd = ""
    private var project: String { String(URL(fileURLWithPath: cwd).lastPathComponent.prefix(256)) }
    private var turn: String?
    private var finished: String?
    private var partial = Data()
    private var discardLine = false
    private static let block = 512 * 1024
    private static let tail = 1024 * 1024

    mutating func read(url: URL, folder: URL, size: Int) throws -> [CompletionEvent] {
        if size < offset { self = Self() }
        lastRead = Date()
        if offset > 0, session == nil { offset = size; return [] }
        guard url.resolvingSymlinksInPath().path == url.path, url.path.hasPrefix(folder.path + "/") else { return [] }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        if offset == 0 {
            // A freshly created file may still contain only part of its metadata line.
            var meta = Data()
            while meta.count < Self.tail {
                guard let next = try handle.read(upToCount: 32_768), !next.isEmpty else { return [] }
                meta.append(next)
                if let end = meta.firstIndex(of: 10) {
                    guard let header = try? JSONDecoder().decode(Header.self, from: meta[..<end]),
                          header.type == "session_meta", let source = header.payload.source,
                          ["cli", "exec", "vscode", "appserver", "app_server", "mcp"].contains(source.lowercased()),
                          header.payload.parent_thread_id == nil,
                          [nil, "user", "realtime_voice"].contains(header.payload.thread_source),
                          let id = UUID(uuidString: header.payload.id)?.uuidString.lowercased(),
                          url.lastPathComponent.lowercased().hasSuffix("-" + id + ".jsonl"),
                          header.payload.cwd.hasPrefix("/") else { offset = size; return [] }
                    session = id
                    cwd = header.payload.cwd
                    offset = end + 1
                    break
                }
            }
            guard session != nil else { offset = size; return [] }
            if size - offset > Self.tail {
                offset = size - Self.tail
                discardLine = true
            }
        }
        try handle.seek(toOffset: UInt64(offset))
        var events: [CompletionEvent] = []
        while offset < size, let data = try handle.read(upToCount: min(Self.block, size - offset)), !data.isEmpty {
            offset += data.count
            var cursor = data.startIndex
            while cursor < data.endIndex {
                let end = data[cursor...].firstIndex(of: 10) ?? data.endIndex
                if !discardLine {
                    if partial.count + end - cursor <= Self.tail { partial.append(contentsOf: data[cursor..<end]) }
                    else { partial.removeAll(); discardLine = true }
                }
                guard end < data.endIndex else { break }
                if !discardLine, let event = consume(partial) { events.append(event) }
                partial.removeAll(keepingCapacity: true)
                discardLine = false
                cursor = end + 1
            }
        }
        return events
    }

    private mutating func consume(_ data: Data) -> CompletionEvent? {
        // Skip model inputs, tool arguments/results, encrypted reasoning and token usage.
        let prefix = data.prefix(224)
        guard prefix.range(of: Data("\"event_msg\"".utf8)) != nil || prefix.range(of: Data("\"turn_context\"".utf8)) != nil,
              let line = try? JSONDecoder().decode(Row.self, from: data), let session,
              let date = (try? Self.fractional.parse(line.timestamp)) ?? (try? Self.whole.parse(line.timestamp)),
              let id = line.payload.turn_id else { return nil }
        let payload = line.payload
        if let owner = payload.thread_id, owner.lowercased() != session { return nil }
        if line.type == "turn_context" {
            if let path = payload.cwd, path.hasPrefix("/") { cwd = path }
            if activity == nil, finished != id { begin(id, at: date) }
            return nil
        }
        guard line.type == "event_msg" else { return nil }
        switch payload.type {
        case "task_started":
            begin(id, at: date)
        case "item_completed":
            guard finished != id else { break }
            if activity == nil { begin(id, at: date) }
            guard turn == id else { break }
            if let name = payload.item?.type, let step = Self.steps[name] { activity?.lastTool = step }
            activity?.updatedAt = date
        case "turn_aborted", "task_complete":
            // An old completion must not remove a newer overlapping turn.
            if turn == id { activity = nil; turn = nil }
            finished = id
            if payload.type == "task_complete" {
                return CompletionEvent(id: stableID(["codex", session, id]), source: .codex,
                    project: project.isEmpty ? "Project" : project, finishedAt: date,
                    summary: ResultText.excerpt(payload.last_agent_message), sessionID: session, workingDirectory: cwd)
            }
        default: break
        }
        return nil
    }

    private mutating func begin(_ id: String, at date: Date) {
        guard let session else { return }
        turn = id
        activity = ActivitySession(id: stableID(["codex", session]), source: .codex,
            project: project.isEmpty ? "Project" : project, sessionID: session, startedAt: date, updatedAt: date)
    }

    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let whole = Date.ISO8601FormatStyle()
    private static let steps = ["CommandExecution": "Running a command", "FileChange": "Editing files",
                                "WebSearch": "Searching", "ImageView": "Viewing an image",
                                "McpToolCall": "Using a tool", "CollabAgentToolCall": "Working with an agent"]

    private struct Header: Decodable {
        let type: String
        let payload: Meta
        struct Meta: Decodable {
            let id, cwd: String
            let source, parent_thread_id, thread_source: String?
        }
    }

    private struct Row: Decodable {
        let timestamp, type: String
        let payload: Payload
        struct Payload: Decodable {
            let type, turn_id, thread_id, cwd, last_agent_message: String?
            let item: Item?
            struct Item: Decodable { let type: String? }
        }
    }
}
