import Foundation
import NotchCore
import Testing
@testable import Turnbell

private final class CodexUpdates {
    private let condition = NSCondition()
    private var updates: [CodexSessionUpdate] = []

    func add(_ update: CodexSessionUpdate) {
        condition.lock()
        updates.append(update)
        condition.broadcast()
        condition.unlock()
    }

    func wait(_ predicate: ([CodexSessionUpdate]) -> Bool) -> [CodexSessionUpdate] {
        let deadline = Date().addingTimeInterval(6)
        condition.lock()
        defer { condition.unlock() }
        while !predicate(updates), condition.wait(until: deadline) {}
        return updates
    }
}

private func sampleCodexURL(home: URL, session: UUID) throws -> URL {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy/MM/dd"
    format.timeZone = TimeZone(secondsFromGMT: 0)
    let dir = home.appendingPathComponent("sessions/" + format.string(from: .now))
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("rollout-test-" + session.uuidString.lowercased() + ".jsonl")
}

private func codexLine(_ type: String, _ payload: [String: Any], _ date: Date = Date()) throws -> Data {
    let row: [String: Any] = ["timestamp": Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date),
                              "type": type, "payload": payload]
    var data = try JSONSerialization.data(withJSONObject: row, options: .sortedKeys)
    data.append(10)
    return data
}

private func appendCodex(_ data: Data, to url: URL) throws {
    let file = try FileHandle(forWritingTo: url)
    defer { try? file.close() }
    try file.seekToEnd()
    try file.write(contentsOf: data)
}

@Test func codexRolloutsBackfillQuietlyAndObserveRealAppendsWithoutHooks() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let session = UUID()
    let path = try sampleCodexURL(home: home, session: session)
    let yesterday = Date().addingTimeInterval(-86400)
    var seed = try codexLine("session_meta", ["id": session.uuidString, "source": "vscode", "thread_source": "user", "cwd": "/work/example"])
    seed += try codexLine("event_msg", ["type": "task_complete", "turn_id": "old", "last_agent_message": "Earlier answer."], yesterday)
    seed += try codexLine("event_msg", ["type": "task_started", "turn_id": "current"], .now.addingTimeInterval(-20))
    try seed.write(to: path)
    let sub = UUID()
    let worker = try sampleCodexURL(home: home, session: sub)
    var nested = try codexLine("session_meta", ["id": sub.uuidString, "source": ["subagent": "review"], "cwd": "/work/example"])
    nested += try codexLine("event_msg", ["type": "task_complete", "turn_id": "worker", "last_agent_message": "Private worker text."], yesterday)
    try nested.write(to: worker)

    let sink = CodexUpdates()
    let monitor = CodexSessionMonitor(home: home, receive: sink.add)
    monitor.start()
    defer { monitor.stop() }
    let initial = try #require(sink.wait { !$0.isEmpty }.first)
    let oldID = stableID(["codex", session.uuidString.lowercased(), "old"])
    #expect(initial.available)
    #expect(initial.historicalIDs == [oldID])
    #expect(initial.completions.map(\.summary) == ["Earlier answer."])
    #expect(initial.active.map(\.sessionID) == [session.uuidString.lowercased()])

    try appendCodex(codexLine("event_msg", ["type": "item_completed", "turn_id": "current",
        "item": ["type": "CommandExecution"]]), to: path)
    let tool = sink.wait { updates in updates.contains { $0.active.first?.lastTool == "Running a command" } }
    #expect(tool.last?.active.first?.lastTool == "Running a command")
    let complete = try codexLine("event_msg", ["type": "task_complete", "turn_id": "current", "last_agent_message": "All tests passed."])
    let half = complete.count / 2
    try appendCodex(complete.prefix(half), to: path)
    Thread.sleep(forTimeInterval: 0.32)
    try appendCodex(complete.suffix(from: half), to: path)
    let terminal = sink.wait { updates in updates.contains { $0.completions.first?.summary == "All tests passed." } }
    let result = try #require(terminal.last)
    #expect(result.active.isEmpty)
    #expect(result.historicalIDs.isEmpty)
    #expect(result.completions.first?.id == stableID(["codex", session.uuidString.lowercased(), "current"]))
    #expect(result.completions.first?.workingDirectory == "/work/example")
    #expect(terminal.flatMap(\.completions).count == 2)
}

@Test func codexNewInstallationFindsFirstLocalTurnAndClearsAnAbort() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let sink = CodexUpdates()
    let monitor = CodexSessionMonitor(home: home, receive: sink.add)
    monitor.start()
    defer { monitor.stop() }
    #expect(sink.wait { !$0.isEmpty }.first?.available == false)

    let id = UUID()
    let path = try sampleCodexURL(home: home, session: id)
    var events = try codexLine("session_meta", ["id": id.uuidString, "source": "cli", "cwd": "/work/first"])
    events += try codexLine("event_msg", ["type": "task_started", "turn_id": "first"])
    try events.write(to: path)
    let active = sink.wait { $0.last?.active.first?.sessionID == id.uuidString.lowercased() }
    #expect(active.last?.available == true)
    #expect(active.last?.active.first?.project == "first")

    try appendCodex(codexLine("event_msg", ["type": "turn_aborted", "turn_id": "first"]), to: path)
    let stopped = sink.wait { $0.last?.available == true && $0.last?.active.isEmpty == true }
    #expect(stopped.last?.active.isEmpty == true)
    #expect(stopped.flatMap(\.completions).isEmpty)
}

@Test func codexSeesRunningTurnBeforeItsWriterClosesEvenWhenFileEventsAreCoalesced() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let session = UUID()
    let path = try sampleCodexURL(home: home, session: session)
    let sink = CodexUpdates()
    let monitor = CodexSessionMonitor(home: home, fileEventsEnabled: false, receive: sink.add)
    monitor.start()
    defer { monitor.stop() }
    let initial = try #require(sink.wait { !$0.isEmpty }.first)
    #expect(initial.available && initial.active.isEmpty)
    #expect(FileManager.default.createFile(atPath: path.path, contents: nil))
    let writer = try FileHandle(forWritingTo: path)
    defer { try? writer.close() }
    try writer.write(contentsOf: codexLine("session_meta", ["id": session.uuidString, "cwd": "/work/live", "source": "exec"]))
    try writer.write(contentsOf: codexLine("event_msg", ["type": "task_started", "turn_id": "live"]))
    let working = sink.wait { $0.last?.active.first?.sessionID == session.uuidString.lowercased() }
    #expect(working.last?.active.count == 1)
    #expect(working.flatMap(\.completions).isEmpty)
    try writer.write(contentsOf: codexLine("event_msg", ["type": "task_complete", "turn_id": "live", "last_agent_message": "Done."]))
    let finished = sink.wait { $0.last?.completions.first?.summary == "Done." }
    #expect(finished.last?.active.isEmpty == true)
    #expect(finished.flatMap(\.completions).count == 1)
}
