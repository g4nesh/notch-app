import Foundation
import Testing
@testable import Turnbell

@Test func activitySnapshotsAreSortedAndExpiredSessionsAreRemoved() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ActivityStore(directory: root)
    try store.prepare()
    let now = Date()
    func post(at start: Date, updated: Date? = nil) throws -> UUID {
        let id = UUID()
        let session = ActivitySession(id: id, source: .codex, project: "Example", sessionID: "session",
                                     startedAt: start, updatedAt: updated)
        let path = store.activityDirectory.appendingPathComponent(id.uuidString + ".json")
        try JSONEncoder().encode(session).write(to: path, options: .atomic)
        return id
    }
    let old = now.addingTimeInterval(-ActivityStore.maximumSilence - 1)
    let expired = try post(at: old)
    let busy = try post(at: old, updated: now.addingTimeInterval(-6))
    let recent = try post(at: now)
    #expect(try store.activeSessions(now: now).map(\.id) == [recent, busy])
    #expect(!FileManager.default.fileExists(atPath: store.activityDirectory
        .appendingPathComponent(expired.uuidString + ".json").path))
}

@Test func activityWatcherDeliversIdleWorkingStepAndFinish() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ActivityStore(directory: root)
    let idle = DispatchSemaphore(value: 0)
    let working = DispatchSemaphore(value: 0)
    let observedTool = DispatchSemaphore(value: 0)
    let monitor = ActivityMonitor(store: store) { sessions in
        if sessions.isEmpty { idle.signal() }
        else if sessions.first?.lastTool == "Shell requested" { observedTool.signal() }
        else { working.signal() }
    }
    try withExtendedLifetime(monitor) {
        monitor.start()
        try #require(idle.wait(timeout: .now() + 3) == .success)
        var session = ActivitySession(id: UUID(), source: .claude, project: "Example",
                                      sessionID: "test", startedAt: Date())
        let url = store.activityDirectory.appendingPathComponent(session.id.uuidString + ".json")
        try JSONEncoder().encode(session).write(to: url, options: .atomic)
        try #require(working.wait(timeout: .now() + 3) == .success)
        session.lastTool = "Shell requested"
        try JSONEncoder().encode(session).write(to: url, options: .atomic)
        try #require(observedTool.wait(timeout: .now() + 3) == .success)
        try FileManager.default.removeItem(at: url)
        #expect(idle.wait(timeout: .now() + 3) == .success)
    }
}
