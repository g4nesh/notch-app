import Foundation
import NotchCore

/// Earlier builds recorded only a completion timestamp and session identifier. When a user
/// opens one of those rows, consult only the corresponding local session's final messages.
enum LegacyResult {
    static func resolve(_ event: CompletionEvent) async -> CompletionEvent {
        guard event.summary == nil || event.workingDirectory == nil else { return event }
        return await Task.detached(priority: .userInitiated) {
            let env = ProcessInfo.processInfo.environment
            let home = FileManager.default.homeDirectoryForCurrentUser
            let variable = event.source == .codex ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR"
            let folder = event.source == .codex ? ".codex" : ".claude"
            let root = env[variable].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
                ?? home.appendingPathComponent(folder)
            return read(event, root: root)
        }.value
    }

    static func read(_ event: CompletionEvent, root: URL) -> CompletionEvent {
        guard let id = event.sessionID.flatMap(UUID.init(uuidString:))?.uuidString.lowercased() else { return event }
        let files = FileManager.default
        var file: URL?
        switch event.source {
        case .claude:
            let projects = root.appendingPathComponent("projects")
            let dirs = (try? files.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
            for dir in dirs {
                let path = dir.appendingPathComponent(id + ".jsonl")
                if files.fileExists(atPath: path.path) { file = path; break }
            }
        case .codex:
            for name in ["sessions", "archived_sessions"] {
                let walk = files.enumerator(at: root.appendingPathComponent(name),
                                          includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                while let url = walk?.nextObject() as? URL {
                    if url.lastPathComponent.hasSuffix("-" + id + ".jsonl") { file = url; break }
                }
                if file != nil { break }
            }
        }
        guard let file, let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return event }

        let decoder = JSONDecoder()
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let whole = Date.ISO8601FormatStyle()
        var match: String?
        var cwd: String?
        var latest = Date.distantPast
        var cursor = data.startIndex
        while cursor < data.endIndex {
            let end = data[cursor...].firstIndex(of: 10) ?? data.endIndex
            let range = cursor..<end
            cursor = end < data.endIndex ? end + 1 : end
            guard range.count < 4_194_304 else { continue }
            switch event.source {
            case .claude:
                guard let row = try? decoder.decode(ClaudeLine.self, from: data[range]),
                      row.type == "assistant", row.isSidechain != true, row.sessionId.lowercased() == id,
                      row.message.stop_reason == "end_turn",
                      let stamp = (try? fractional.parse(row.timestamp)) ?? (try? whole.parse(row.timestamp)),
                      stamp > latest, (0...20).contains(event.finishedAt.timeIntervalSince(stamp)) else { continue }
                let answer = row.message.content.compactMap { $0.type == "text" ? $0.text : nil }.joined(separator: "\n")
                guard let excerpt = ResultText.excerpt(answer) else { continue }
                latest = stamp
                match = excerpt
                cwd = row.cwd
            case .codex:
                guard let row = try? decoder.decode(CodexLine.self, from: data[range]) else { continue }
                if row.type == "session_meta", row.payload.id?.lowercased() == id { cwd = row.payload.cwd }
                if row.type == "event_msg", row.payload.type == "task_complete",
                   let turn = row.payload.turn_id,
                   stableID(["codex", event.sessionID ?? id, turn]) == event.id {
                    match = ResultText.excerpt(row.payload.last_agent_message)
                }
            }
        }
        var resolved = event
        if let match, resolved.summary == nil { resolved.summary = match }
        if resolved.workingDirectory == nil, let cwd, cwd.hasPrefix("/"), !cwd.contains("\u{0}") {
            resolved.workingDirectory = cwd
        }
        return resolved
    }

    private struct ClaudeLine: Decodable {
        let type, sessionId, timestamp, cwd: String
        let isSidechain: Bool?
        let message: Message

        struct Message: Decodable {
            let stop_reason: String?
            let content: [Block]
        }
        struct Block: Decodable {
            let type: String
            let text: String?
        }
    }

    private struct CodexLine: Decodable {
        let type: String
        let payload: Payload
        struct Payload: Decodable {
            let type, id, cwd, turn_id, last_agent_message: String?
        }
    }
}
