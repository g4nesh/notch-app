import Foundation
import NotchCore
import Testing
@testable import Turnbell

@Test func excerptsAreReadableAndBounded() {
    #expect(ResultText.excerpt(" \n") == nil)
    #expect(ResultText.excerpt("**Fixed** the [view](https://example.com/v).\n- Tests passed.") ==
            "Fixed the view.\nTests passed.")
    let long = ResultText.excerpt(String(repeating: "Completed a step. ", count: 300))
    #expect((long?.count ?? 0) <= 900)
    #expect(long?.last == "…")
    let detailed = "Repaired hover.\n" + String(repeating: "Implementation details. ", count: 90) + "\n18 tests passed."
    let concise = ResultText.excerpt(detailed) ?? ""
    #expect(concise.hasPrefix("Repaired hover."))
    #expect(concise.hasSuffix("18 tests passed."))
    #expect(concise.count <= 900)
}

@Test func replyFallbackUsesSameReceiptAsHook() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CompletionStore(directory: dir)
    let marker = UUID()
    let event = CompletionEvent(id: UUID(), source: .claude, project: "Example", finishedAt: .now,
                                summary: "Original", sessionID: UUID().uuidString, workingDirectory: dir.path)
    try ReplyReceipt.storeIfNeeded(id: marker, for: event, result: "New reply", store: store)
    let first = try store.importFiles()
    #expect(first.history.first?.summary == "New reply")
    #expect(first.history.first?.workingDirectory == dir.path)
    try ReplyReceipt.storeIfNeeded(id: marker, for: event, result: "New reply", store: store)
    #expect(try store.importFiles().arrivals.isEmpty)
}

@Test func emptyStopAndFullReplyProduceOneCompleteHistoryRowInEitherOrder() throws {
    for hookFirst in [true, false] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CompletionStore(directory: dir)
        try store.prepare()
        let id = UUID(), session = UUID().uuidString.lowercased()
        let event = CompletionEvent(id: UUID(), source: .codex, project: "Example", finishedAt: .now,
                                    summary: nil, sessionID: session, workingDirectory: dir.path)
        let fields = ["id": id.uuidString, "source": "codex", "project": "Example",
                      "sessionID": session, "finishedAt": "2026-04-02T10:00:00Z"]
        let hook = store.inbox.appendingPathComponent(id.uuidString + ".json")
        if hookFirst { try JSONEncoder().encode(fields).write(to: hook) }
        else { try ReplyReceipt.storeIfNeeded(id: id, for: event, result: "All tests passed.", store: store) }
        #expect(try store.importFiles().arrivals.count == 1)
        if hookFirst { try ReplyReceipt.storeIfNeeded(id: id, for: event, result: "All tests passed.", store: store) }
        else { try JSONEncoder().encode(fields).write(to: hook) }
        let result = try store.importFiles()
        #expect(result.arrivals.isEmpty)
        #expect(result.history.count == 1)
        #expect(result.history.first?.summary == "All tests passed.")
        #expect(result.history.first?.workingDirectory == dir.path)
    }
}

@Test func oldClaudeResultSelectsFinishedTurnBeforeItsReceipt() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let folder = dir.appendingPathComponent("projects/test-folder")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let id = UUID().uuidString.lowercased()
    let now = Date()
    var data = Data()
    for (offset, answer, reason) in [(-9.0, "Thinking", "tool_use"), (-0.5, "First final", "end_turn"),
                                     (1.0, "Later final", "end_turn")] {
        let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(now.addingTimeInterval(offset))
        let message: [String: Any] = ["content": [["type": "text", "text": answer]], "stop_reason": reason]
        let row: [String: Any] = ["type": "assistant", "sessionId": id, "cwd": "/tmp/example",
                                  "timestamp": stamp, "message": message]
        data.append(try JSONSerialization.data(withJSONObject: row))
        data.append(10)
    }
    try data.write(to: folder.appendingPathComponent(id + ".jsonl"))
    let event = CompletionEvent(id: UUID(), source: .claude, project: "example", finishedAt: now, summary: nil, sessionID: id)
    let recovered = LegacyResult.read(event, root: dir)
    #expect(recovered.summary == "First final")
    #expect(recovered.workingDirectory == "/tmp/example")
}

@Test func oldCodexResultMatchesItsOriginalTurnIdentifier() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let folder = dir.appendingPathComponent("sessions/2026/01/01")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let id = UUID().uuidString.lowercased()
    let records = [
        ["type": "session_meta", "payload": ["id": id, "cwd": "/project"]],
        ["type": "event_msg", "payload": ["type": "task_complete", "turn_id": "one", "last_agent_message": "First"]],
        ["type": "event_msg", "payload": ["type": "task_complete", "turn_id": "two", "last_agent_message": "Second"]],
    ] as [[String: Any]]
    var data = Data()
    for record in records { data.append(try JSONSerialization.data(withJSONObject: record)); data.append(10) }
    try data.write(to: folder.appendingPathComponent("rollout-date-" + id + ".jsonl"))
    let event = CompletionEvent(id: stableID(["codex", id, "one"]), source: .codex, project: "project",
                                finishedAt: .now, summary: nil, sessionID: id)
    let recovered = LegacyResult.read(event, root: dir)
    #expect(recovered.summary == "First")
    #expect(recovered.workingDirectory == "/project")
}
