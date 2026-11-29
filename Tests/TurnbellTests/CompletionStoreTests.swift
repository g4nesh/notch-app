import Foundation
import Testing
@testable import Turnbell

private func withStore(_ run: (CompletionStore) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = CompletionStore(directory: directory)
    try store.prepare()
    defer { try? FileManager.default.removeItem(at: directory) }
    try run(store)
}

@discardableResult
private func post(_ store: CompletionStore, id: UUID = UUID(), source: String = "codex",
                  at time: String = "2026-04-02T10:00:00Z", fileID: UUID? = nil) throws -> UUID {
    let fields = ["id": id.uuidString, "source": source, "project": "sample", "finishedAt": time]
    let url = store.inbox.appendingPathComponent((fileID ?? id).uuidString.lowercased() + ".json")
    try JSONEncoder().encode(fields).write(to: url, options: .atomic)
    return id
}

@Test func importsBothProvidersAndSurvivesRestart() throws {
    try withStore { store in
        let newest = try post(store, source: "claude", at: "2026-04-02T10:00:00.950Z")
        let oldest = try post(store)
        let first = try store.importFiles()
        #expect(first.arrivals.map(\.id) == [oldest, newest])
        #expect(first.history.map(\.source) == [.claude, .codex])
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.inbox.path).isEmpty)
        try post(store, id: newest, source: "claude")
        let restart = try CompletionStore(directory: store.historyFile.deletingLastPathComponent()).importFiles()
        #expect(restart.history == first.history)
        #expect(restart.arrivals.isEmpty)
    }
}

@Test func capsHistoryAndAcceptsOnlyCompleteMatchingEvents() throws {
    try withStore { store in
        for index in 0..<45 {
            try post(store, at: String(format: "2026-04-02T10:00:%02dZ", index))
        }
        let differentID = try post(store, fileID: UUID())
        try post(store, source: "unknown")
        let unfinished = store.inbox.appendingPathComponent(".staged.tmp")
        try Data("partial".utf8).write(to: unfinished)
        let result = try store.importFiles()
        #expect(result.arrivals.count == 45)
        #expect(result.history.count == 40)
        #expect(!result.history.map(\.id).contains(differentID))
        #expect(result.history.first?.id == result.arrivals.last?.id)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.inbox.path) == [".staged.tmp"])
    }
}

@Test func preservesUnreadableHistoryAndContinuesDelivery() throws {
    try withStore { store in
        try Data("bad history".utf8).write(to: store.historyFile)
        let id = try post(store)
        #expect(try store.importFiles().history.first?.id == id)
        let files = try FileManager.default.contentsOfDirectory(atPath: store.historyFile.deletingLastPathComponent().path)
        #expect(files.contains { $0.hasPrefix("History-unreadable-") })
    }
}

@Test func keepsUnacknowledgedEventsWhenHistoryCannotBeSaved() throws {
    try withStore { store in
        try FileManager.default.createDirectory(at: store.historyFile, withIntermediateDirectories: false)
        let id = try post(store)
        #expect(throws: (any Error).self) { try store.importFiles() }
        let file = store.inbox.appendingPathComponent(id.uuidString.lowercased() + ".json")
        #expect(FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.removeItem(at: store.historyFile)
        #expect(try store.importFiles().arrivals.first?.id == id)
    }
}

@Test func watcherBackfillsAtStartupAndDeliversLiveAtomicWrites() throws {
    try withStore { store in
        let backfill = try post(store)
        let live = UUID()
        let didBackfill = DispatchSemaphore(value: 0)
        let didDeliver = DispatchSemaphore(value: 0)
        let monitor = InboxMonitor(store: store) { result, initial in
            if initial && result.history.map(\.id) == [backfill] { didBackfill.signal() }
            if !initial && result.arrivals.map(\.id) == [live] { didDeliver.signal() }
        }
        try withExtendedLifetime(monitor) {
            monitor.start()
            try #require(didBackfill.wait(timeout: .now() + 4) == .success)
            try post(store, id: live, source: "claude")
            #expect(didDeliver.wait(timeout: .now() + 4) == .success)
        }
    }
}

@Test func sessionActionsLinkOrCopyOnlyValidatedSessionIDs() {
    func event(_ source: AgentSource, _ sessionID: String?) -> CompletionEvent {
        CompletionEvent(id: UUID(), source: source, project: "sample", finishedAt: Date(),
                        summary: nil, sessionID: sessionID)
    }
    let id = UUID().uuidString.lowercased()
    let codex = NotchSessionAction(event: event(.codex, id.uppercased()))
    #expect(codex?.link?.absoluteString == "codex://threads/\(id)")
    #expect(codex?.command == "codex resume \(id)")
    let claude = NotchSessionAction(event: event(.claude, id))
    #expect(claude?.link == nil)
    #expect(claude?.command == "claude --resume \(id)")
    #expect(NotchSessionAction(event: event(.codex, "../other")) == nil)
    #expect(NotchSessionAction(event: event(.claude, nil)) == nil)
}

@Test func localChecksReachBothAcknowledgmentsWithoutEnteringHistory() throws {
    try withStore { store in
        let session = "notch-check:" + UUID().uuidString
        for source in AgentSource.allCases {
            let id = UUID()
            let object = ["source": source.rawValue, "project": "Local check", "id": id.uuidString,
                          "sessionID": session, "finishedAt": "2026-04-02T10:00:00Z"]
            let url = store.inbox.appendingPathComponent(id.uuidString + ".json")
            try JSONEncoder().encode(object).write(to: url, options: .atomic)
        }
        let result = try store.importFiles()
        #expect(Set(result.checks.map(\.source)) == Set(AgentSource.allCases))
        #expect(result.arrivals.isEmpty)
        #expect(result.history.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.historyFile.path))
        #expect(!isLocalCheckSession("notch-check:arbitrary"))
    }
}

@Test func observedCodexHistoryIsQuietAndHookReceiptsStayUnique() throws {
    try withStore { store in
        let history = CompletionEvent(id: UUID(), source: .codex, project: "example",
             finishedAt: .now, summary: "Previous result", sessionID: UUID().uuidString, workingDirectory: "/tmp")
        let live = CompletionEvent(id: UUID(), source: .codex, project: "example",
             finishedAt: .now, summary: "Live result", sessionID: UUID().uuidString, workingDirectory: "/tmp")
        let first = try store.importFiles(observed: [history, live], historical: [history.id])
        #expect(first.arrivals.map(\.id) == [live.id])
        #expect(Set(first.history.map(\.id)) == [history.id, live.id])
        try ReplyReceipt.storeIfNeeded(id: live.id, for: live, result: "Live result", store: store)
        let second = try store.importFiles(observed: [history, live])
        #expect(second.arrivals.isEmpty)
        #expect(second.history == first.history)
    }
}
