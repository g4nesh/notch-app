import Foundation
import Darwin

struct HookInspection: Decodable {
    let helper: Bool
    let helperCurrent: Bool?
    let events: [String: Bool]

    var isComplete: Bool { helper && helperCurrent != false && !events.isEmpty && events.values.allSatisfy { $0 } }
    var hasHooks: Bool { events.values.contains(true) }
    var missing: [String] { events.filter { !$0.value }.map(\.key).sorted() }
}

struct TrustReport {
    let unapproved: [String]
    let disabled: [String]
    let undiscovered: [String]
}

struct DiagnosticFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum HookDiagnostics {
    static var bundledHelper: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/turnbell-hook")
    }

    static var installedHelper: URL {
        let home = ProcessInfo.processInfo.environment["HOME"]
        let directory = home.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser
        return directory.appendingPathComponent("Library/Application Support/Turnbell/bin/turnbell-hook")
    }

    private static func stopAfterDeadline(_ process: Process) -> DispatchWorkItem {
        let deadline = DispatchWorkItem {
            if process.isRunning { process.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.75) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 7, execute: deadline)
        return deadline
    }

    static func runHelper(_ executable: URL, _ action: String, _ source: AgentSource? = nil, input: Data? = nil) throws -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = [action] + (source.map { [$0.rawValue] } ?? [])
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let writer = Pipe()
        _ = fcntl(writer.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.standardInput = writer
        try process.run()
        let deadline = stopAfterDeadline(process)
        defer { deadline.cancel() }
        if let input { try writer.fileHandleForWriting.write(contentsOf: input) }
        try writer.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: data.prefix(650), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "Turnbell: ", with: "")
            throw DiagnosticFailure(message.isEmpty ? "The hook helper did not respond." : message)
        }
        return data
    }

    static var deliveryHelper: URL {
        let installed = installedHelper
        return FileManager.default.isExecutableFile(atPath: installed.path) ? installed : bundledHelper
    }

    static func deliverCheck(_ source: AgentSource, token: String, event: String, helper: URL) throws {
        var payload = ["session_id": token, "turn_id": token, "cwd": "/Local check", "hook_event_name": event]
        if event == "PreToolUse" { payload["tool_name"] = "Read" }
        if event == "Stop" { payload["last_assistant_message"] = "Result received." }
        let input = try JSONEncoder().encode(payload)
        _ = try runHelper(helper, "deliver", source, input: input)
    }

    /// Ask the running engine's hook registry which user-level commands it accepts.
    /// This creates no model thread and never changes hook approval.
    static func codexTrust(_ binary: URL, expected: [String]) throws -> TrustReport {
        let process = Process()
        process.executableURL = binary
        process.arguments = ["app-server", "--stdio"]
        let stdin = Pipe(), stdout = Pipe()
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        try process.run()
        let deadline = stopAfterDeadline(process)
        defer {
            try? stdin.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            deadline.cancel()
        }
        var pending = Data()
        func send(_ object: [String: Any]) throws {
            var bytes = try JSONSerialization.data(withJSONObject: object)
            bytes.append(0x0a)
            try stdin.fileHandleForWriting.write(contentsOf: bytes)
        }
        func result(_ id: Int) throws -> [String: Any] {
            while true {
                while let end = pending.firstIndex(of: 0x0a) {
                    let line = pending.prefix(upTo: end)
                    pending.removeSubrange(...end)
                    guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                          message["id"] as? Int == id else { continue }
                    guard let reply = message["result"] as? [String: Any] else {
                        throw DiagnosticFailure("This Codex version could not report hook trust.")
                    }
                    return reply
                }
                guard pending.count < 4 * 1024 * 1024 else {
                    throw DiagnosticFailure("Codex returned an unreadable hook list.")
                }
                let bytes = stdout.fileHandleForReading.availableData
                guard !bytes.isEmpty else { throw DiagnosticFailure("Codex did not return its hook list.") }
                pending.append(bytes)
            }
        }
        try send(["id": 1, "method": "initialize", "params": [
            "clientInfo": ["name": "notch_settings", "version": "1"],
            "capabilities": ["experimentalApi": true]
        ]])
        _ = try result(1)
        try send(["method": "initialized"])
        try send(["id": 2, "method": "hooks/list", "params": [
            "cwds": [FileManager.default.homeDirectoryForCurrentUser.path]
        ]])
        guard let entries = try result(2)["data"] as? [[String: Any]], let entry = entries.first,
              let hooks = entry["hooks"] as? [[String: Any]] else {
            throw DiagnosticFailure("Codex returned an unreadable hook list.")
        }
        let path = installedHelper.path.replacingOccurrences(of: "'", with: "'\\''")
        let wanted = "'\(path)' deliver codex"
        let owned = hooks.filter { $0["command"] as? String == wanted }
        var unapproved: [String] = [], disabled: [String] = [], undiscovered: [String] = []
        for name in expected.sorted() {
            guard let hook = owned.first(where: { ($0["eventName"] as? String)?.lowercased() == name.lowercased() }) else {
                undiscovered.append(name)
                continue
            }
            if hook["enabled"] as? Bool != true { disabled.append(name) }
            if !["trusted", "managed"].contains(hook["trustStatus"] as? String ?? "") { unapproved.append(name) }
        }
        return TrustReport(unapproved: unapproved, disabled: disabled, undiscovered: undiscovered)
    }
}
