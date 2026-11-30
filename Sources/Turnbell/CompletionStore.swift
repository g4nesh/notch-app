import Foundation
import NotchCore
import os

func isLocalCheckSession(_ session: String?) -> Bool {
    let prefix = "notch-check:"
    guard let session, session.hasPrefix(prefix) else { return false }
    return UUID(uuidString: String(session.dropFirst(prefix.count))) != nil
}

enum AgentSource: String, Codable, CaseIterable {
    case codex, claude

    var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude"
        }
    }
}

struct CompletionEvent: Identifiable, Codable, Equatable {
    let id: UUID
    let source: AgentSource
    let project: String
    let finishedAt: Date
    var summary: String?
    let sessionID: String?
    var workingDirectory: String? = nil

    static func preview(_ source: AgentSource) -> Self {
        .init(id: UUID(), source: source, project: "Local check", finishedAt: Date(),
              summary: nil, sessionID: nil)
    }
}

enum ReplyReceipt {
    static func storeIfNeeded(id: UUID, for event: CompletionEvent, result: String,
                              store: CompletionStore = .applicationStore) throws {
        let receipt = CompletionEvent(id: id, source: event.source, project: event.project,
            finishedAt: Date(), summary: ResultText.excerpt(result), sessionID: event.sessionID,
            workingDirectory: event.workingDirectory)
        try store.prepare()
        // The Stop hook may finish with no text or arrive during this write.
        // Independent files let the importer combine both halves by turn ID.
        let file = store.inbox.appendingPathComponent(id.uuidString.lowercased() + ".reply.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        try encoder.encode(receipt).write(to: file, options: .atomic)
    }
}

struct ImportResult {
    let history: [CompletionEvent]
    let arrivals: [CompletionEvent]
    let checks: [CompletionEvent]
    let historyChanged: Bool
}

/// The hook's atomic rename is the handoff. Commit history before acknowledging files
/// so an interrupted import can be retried without duplicating a completion.
struct CompletionStore {
    static let capacity = 40
    let inbox: URL
    let historyFile: URL
    private let files = FileManager.default

    init(directory: URL) {
        inbox = directory.appendingPathComponent("Inbox", isDirectory: true)
        historyFile = directory.appendingPathComponent("History.json")
    }

    static var applicationStore: Self {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return Self(directory: support.appendingPathComponent("Turnbell", isDirectory: true))
    }

    func prepare() throws {
        try files.createDirectory(at: inbox, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
    }

    func importFiles(observed: [CompletionEvent] = [], historical: Set<UUID> = []) throws -> ImportResult {
        try prepare()
        let history = try loadHistory()
        let candidates = try files.contentsOfDirectory(at: inbox,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles])
        var acknowledged: [URL] = []
        var checks: [CompletionEvent] = []
        let existing = Set(history.map(\.id))
        var turns = [UUID: CompletionEvent]()
        for event in history { turns[event.id] = event }
        let decoder = JSONDecoder()
        let whole = Date.ISO8601FormatStyle()
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            guard let date = (try? fractional.parse(value)) ?? (try? whole.parse(value)) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                         debugDescription: "Invalid completion timestamp"))
            }
            return date
        }

        func merge(_ event: CompletionEvent) {
            let id = event.id
            if isLocalCheckSession(event.sessionID) {
                checks.append(event)
            } else if var previous = turns[id] {
                guard previous.source == event.source,
                      previous.sessionID?.lowercased() == event.sessionID?.lowercased() else { return }
                previous.summary = previous.summary ?? event.summary
                previous.workingDirectory = previous.workingDirectory ?? event.workingDirectory
                turns[id] = previous
            } else {
                turns[id] = event
            }
        }
        for event in observed { merge(event) }

        for url in candidates where url.pathExtension == "json" {
            var stem = url.deletingPathExtension()
            if stem.pathExtension == "reply" { stem.deletePathExtension() }
            guard let id = UUID(uuidString: stem.lastPathComponent) else { continue }
            guard let metadata = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  metadata.isRegularFile == true, metadata.isSymbolicLink != true else { continue }
            if metadata.fileSize ?? 0 > 32_768 {
                acknowledged.append(url)
                continue
            }
            let data = try Data(contentsOf: url)
            acknowledged.append(url)
            guard let event = try? decoder.decode(CompletionEvent.self, from: data),
                  event.id == id, !event.project.isEmpty, event.project.count <= 256 else { continue }
            merge(event)
        }

        let combined = turns.values.sorted {
            ($0.finishedAt, $0.id.uuidString) > ($1.finishedAt, $1.id.uuidString)
        }
        let arrivals = combined.reversed().filter { !existing.contains($0.id) && !historical.contains($0.id) }
        let recent = Array(combined.prefix(Self.capacity))
        let changed = recent != history
        if changed {
            try JSONEncoder().encode(recent).write(to: historyFile, options: .atomic)
        }
        // A cleanup failure must not suppress a reminder already committed to history.
        // A later scan recognizes the saved UUID and retries the removal.
        for url in acknowledged { try? files.removeItem(at: url) }
        return ImportResult(history: recent, arrivals: arrivals, checks: checks, historyChanged: changed)
    }

    private func loadHistory() throws -> [CompletionEvent] {
        guard files.fileExists(atPath: historyFile.path) else { return [] }
        let data = try Data(contentsOf: historyFile)
        do {
            return try JSONDecoder().decode([CompletionEvent].self, from: data)
        } catch {
            let backup = historyFile.deletingLastPathComponent()
                .appendingPathComponent("History-unreadable-\(UUID().uuidString).json")
            try files.moveItem(at: historyFile, to: backup)
            return []
        }
    }
}

final class InboxMonitor {
    private let queue = DispatchQueue(label: "com.g4nesh.Turnbell.inbox", qos: .utility)
    private let store: CompletionStore
    private let receive: (ImportResult, Bool) -> Void
    private var watcher: DispatchSourceFileSystemObject?
    private var retry: DispatchWorkItem?
    private var firstScan = true
    private var pending: [UUID: CompletionEvent] = [:]
    private var historicalIDs = Set<UUID>()
    private let log = Logger(subsystem: "com.g4nesh.Turnbell", category: "Inbox")

    init(store: CompletionStore, receive: @escaping (ImportResult, Bool) -> Void) {
        self.store = store
        self.receive = receive
    }

    func start() {
        rescan()
    }

    func rescan() {
        queue.async { [self] in
            if watcher == nil { connect() } else { scan() }
        }
    }

    func ingest(_ events: [CompletionEvent], historical: Set<UUID>) {
        guard !events.isEmpty else { return }
        queue.async { [self] in
            for event in events { pending[event.id] = event }
            historicalIDs.formUnion(historical)
            scan()
        }
    }

    private func connect() {
        do {
            try store.prepare()
            let fd = open(store.inbox.path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .revoke], queue: queue)
            watcher = source
            source.setCancelHandler { close(fd) }
            source.setEventHandler { [weak self] in
                guard let self, let change = self.watcher?.data else { return }
                if !change.intersection([.rename, .delete, .revoke]).isEmpty {
                    self.watcher?.cancel()
                    self.watcher = nil
                    self.scheduleRetry()
                } else {
                    self.scan()
                }
            }
            source.activate()
            scan()
        } catch {
            log.error("Unable to open the completion inbox; retrying.")
            scheduleRetry()
        }
    }

    private func scan() {
        do {
            let result = try store.importFiles(observed: Array(pending.values), historical: historicalIDs)
            pending.removeAll()
            historicalIDs.removeAll()
            if firstScan || result.historyChanged || !result.arrivals.isEmpty || !result.checks.isEmpty { receive(result, firstScan) }
            firstScan = false
        } catch {
            log.error("Unable to import completions; retrying.")
            scheduleRetry()
        }
    }

    private func scheduleRetry() {
        guard retry == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retry = nil
            if self.watcher == nil { self.connect() } else { self.scan() }
        }
        retry = item
        queue.asyncAfter(deadline: .now() + 2, execute: item)
    }

    deinit {
        watcher?.cancel()
        retry?.cancel()
    }
}
