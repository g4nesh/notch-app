import AppKit
import Darwin
import Foundation
import NotchCore

struct ReplyFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum AgentReply {
    private static let delivery = ReplyDelivery()

    static func canReply(to event: CompletionEvent) -> Bool {
        guard let raw = event.sessionID, UUID(uuidString: raw) != nil else { return false }
        return event.source == .codex || event.workingDirectory?.hasPrefix("/") == true
    }

    static func send(_ prompt: String, to event: CompletionEvent) async throws -> String {
        try await delivery.send(prompt, to: event)
    }

    static func executable(for source: AgentSource) -> URL? {
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser
        var candidates: [URL] = []
        if source == .codex {
            for id in ["com.openai.codex", "com.openai.chat"] {
                guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
                candidates.append(app.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"))
                candidates.append(app.appendingPathComponent("Contents/Resources/codex"))
            }
        }
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
        let directories = path.filter { $0.hasPrefix("/") }.map(String.init)
            + [home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
        candidates += directories.map { URL(fileURLWithPath: $0).appendingPathComponent(source.rawValue) }
        if let found = candidates.first(where: { files.isExecutableFile(atPath: $0.path) }) { return found }
        guard source == .claude else { return nil }

        // Claude Desktop installs versioned copies of its Code CLI outside the shell PATH.
        let desktop = home.appendingPathComponent("Library/Application Support/Claude/claude-code")
        let versions = (try? files.contentsOfDirectory(at: desktop, includingPropertiesForKeys: nil,
                                                        options: .skipsHiddenFiles)) ?? []
        for version in versions.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }) {
            let builds = (try? files.contentsOfDirectory(at: version, includingPropertiesForKeys: nil,
                                                          options: .skipsHiddenFiles)) ?? []
            for build in builds {
                let cli = build.appendingPathComponent("claude.app/Contents/MacOS/claude")
                if files.isExecutableFile(atPath: cli.path) { return cli }
            }
        }
        return nil
    }

    struct Answer { let text: String; let receiptID: UUID }

    /// Synchronous child I/O runs off the main thread. No prompt goes through a shell or into argv.
    static func run(_ prompt: String, for event: CompletionEvent, executable: URL,
                    requestID: UUID, environment: [String: String]) throws -> Answer {
        guard let raw = event.sessionID, let session = UUID(uuidString: raw)?.uuidString.lowercased() else {
            throw ReplyFailure("This turn has no local session identifier.")
        }
        var directory: URL?
        if let path = event.workingDirectory {
            var folder: ObjCBool = false
            guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &folder),
                  folder.boolValue else { throw ReplyFailure("The original project folder is unavailable.") }
            directory = URL(fileURLWithPath: path, isDirectory: true)
        } else if event.source == .claude {
            throw ReplyFailure("The original Claude project folder is unavailable for this turn.")
        }

        var env = environment
        env["NOTCH_REPLY_ID"] = requestID.uuidString.lowercased()
        env["NOTCH_REPLY_SESSION_ID"] = session
        env["NOTCH_REPLY_PROVIDER"] = event.source.rawValue
        let args = event.source == .codex ? ["app-server", "--stdio"] : ["--print", "--resume", session, "--output-format", "json"]
        let child = try ReplyProcess(executable: executable, arguments: args, cwd: directory, environment: env)
        defer { child.close() }

        switch event.source {
        case .codex:
            do {
                return try codexReply(prompt: prompt, session: session, child: child)
            } catch is WriterHeld {
                // Only an explicit pre-submission writer conflict enters this path.
                // The owning desktop/terminal client receives the queued input and runs it.
                throw try CodexQueue.enqueue(prompt, session: session, clientID: requestID, child: child)
            }
        case .claude:
            try child.write(Data(prompt.utf8))
            child.endInput()
            while let message = try child.nextMessage() {
                guard message["type"] as? String == "result" else { continue }
                let body = (message["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard message["is_error"] as? Bool == false, message["subtype"] as? String == "success" else {
                    throw ReplyFailure(body.isEmpty ? "Claude could not complete the follow-up." : String(body.prefix(500)))
                }
                guard (message["session_id"] as? String)?.lowercased() == session else {
                    throw ReplyFailure("Claude did not confirm the selected conversation. Check its history before sending again.")
                }
                guard !body.isEmpty else { throw ReplyFailure("Claude finished without a text response.") }
                return Answer(text: body, receiptID: requestID)
            }
            throw child.failure(fallback: "Claude closed before confirming a reply. Check the session before sending again.")
        }
    }

    private struct WriterHeld: Error {}

    private static func codexReply(prompt: String, session: String, child: ReplyProcess) throws -> Answer {
        // Resume first, then send only after the server echoes the selected thread ID.
        // Omitting overrides preserves the thread's original model, cwd, and permissions.
        try child.send(CodexQueue.initialization)
        var turnID: String?
        var latest = ""
        while let message = try child.nextMessage() {
            if let id = message["id"], let method = message["method"] as? String {
                try child.send(["id": id, "error": ["code": -32601, "message": "The notch cannot fulfill \(method)."]])
                if let turnID {
                    try child.send(["id": 4, "method": "turn/interrupt", "params": ["threadId": session, "turnId": turnID]])
                }
                throw ReplyFailure("This turn requires an interactive action in Codex. Review the session before sending again.")
            }
            if let number = message["id"] as? Int {
                if let error = message["error"] as? [String: Any] {
                    let description = error["message"] as? String ?? "Codex could not resume this conversation."
                    if number == 2, description.localizedCaseInsensitiveContains("active writer") { throw WriterHeld() }
                    throw ReplyFailure(String(description.prefix(500)))
                }
                let result = message["result"] as? [String: Any]
                switch number {
                case 1:
                    try child.send(["method": "initialized"])
                    try child.send(["id": 2, "method": "thread/resume", "params": ["threadId": session, "excludeTurns": true]])
                case 2:
                    guard let thread = result?["thread"] as? [String: Any],
                          (thread["id"] as? String)?.lowercased() == session else {
                        throw ReplyFailure("Codex could not confirm the selected conversation.")
                    }
                    if (thread["status"] as? [String: Any])?["type"] as? String == "active" {
                        throw ReplyFailure("This conversation is still running. Wait for its next result.")
                    }
                    try child.send(["id": 3, "method": "turn/start", "params": [
                        "threadId": session, "input": [["type": "text", "text": prompt]]
                    ]])
                case 3:
                    guard let turn = result?["turn"] as? [String: Any], let id = turn["id"] as? String else {
                        throw ReplyFailure("Codex did not confirm the new turn. Check the session before sending again.")
                    }
                    turnID = id
                default: break
                }
                continue
            }
            guard let turnID, let params = message["params"] as? [String: Any],
                  params["threadId"] as? String == session else { continue }
            switch message["method"] as? String {
            case "item/completed":
                guard params["turnId"] as? String == turnID, let item = params["item"] as? [String: Any],
                      item["type"] as? String == "agentMessage", item["phase"] as? String != "commentary",
                      let text = item["text"] as? String else { continue }
                latest = text
            case "turn/completed":
                guard let turn = params["turn"] as? [String: Any], turn["id"] as? String == turnID else { continue }
                guard turn["status"] as? String == "completed" else {
                    let detail = (turn["error"] as? [String: Any])?["message"] as? String
                    throw ReplyFailure(String((detail ?? "Codex stopped before finishing this turn.").prefix(500)))
                }
                let items = turn["items"] as? [[String: Any]] ?? []
                let end = items.last { $0["type"] as? String == "agentMessage" && $0["phase"] as? String != "commentary" }
                let text = (end?["text"] as? String ?? latest).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw ReplyFailure("Codex finished without a text response.") }
                return Answer(text: text, receiptID: stableID(["codex", session, turnID]))
            default: break
            }
        }
        throw child.failure(fallback: "Codex closed before confirming a reply. Check the session before sending again.")
    }
}

private actor ReplyDelivery {
    private var pending: Set<String> = []

    func send(_ prompt: String, to event: CompletionEvent) async throws -> String {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReplyFailure("Enter a follow-up first.")
        }
        guard AgentReply.canReply(to: event), let session = event.sessionID else {
            throw ReplyFailure("This turn is missing its original session or project folder.")
        }
        let key = event.source.rawValue + "/" + session.lowercased()
        guard pending.insert(key).inserted else { throw ReplyFailure("A reply to this conversation is already running.") }
        defer { pending.remove(key) }
        let id = UUID()
        let response: AgentReply.Answer = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    guard let executable = AgentReply.executable(for: event.source) else {
                        throw ReplyFailure("The local \(event.source.displayName) CLI could not be found.")
                    }
                    let reply = try AgentReply.run(prompt, for: event, executable: executable, requestID: id,
                                                   environment: ProcessInfo.processInfo.environment)
                    continuation.resume(returning: reply)
                } catch { continuation.resume(throwing: error) }
            }
        }
        do {
            try ReplyReceipt.storeIfNeeded(id: response.receiptID, for: event, result: response.text)
            return response.text
        } catch {
            return response.text + "\n\nThe reply finished, but its summary could not be saved to Recent."
        }
    }
}

final class ReplyProcess {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let errorGroup = DispatchGroup()
    private lazy var timeout = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    private var errorTail = Data()
    private var buffer = Data()
    private var eof = false
    private var inputClosed = false
    private let lock = NSLock()

    init(executable: URL, arguments: [String], cwd: URL?, environment: [String: String]) throws {
        let process = self.process
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = cwd ?? FileManager.default.homeDirectoryForCurrentUser
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        errorGroup.enter()
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { errorGroup.leave() }
            while true {
                let data = errors.fileHandleForReading.availableData
                if data.isEmpty { return }
                lock.lock()
                errorTail.append(data.suffix(2048))
                errorTail = errorTail.suffix(2048)
                lock.unlock()
            }
        }
        timeout.setEventHandler { Self.stop(process) }
        timeout.schedule(deadline: .now() + 3600)
        timeout.activate()
    }

    func write(_ data: Data) throws { try input.fileHandleForWriting.write(contentsOf: data) }
    func send(_ message: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(10)
        try write(data)
    }

    func endInput() {
        guard !inputClosed else { return }
        inputClosed = true
        try? input.fileHandleForWriting.close()
    }

    func nextMessage() throws -> [String: Any]? {
        while true {
            if let newline = buffer.firstIndex(of: 10) {
                let line = buffer.prefix(upTo: newline)
                buffer.removeSubrange(...newline)
                if let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { return message }
                continue
            }
            if eof {
                defer { buffer = Data() }
                return (try? JSONSerialization.jsonObject(with: buffer)) as? [String: Any]
            }
            guard buffer.count <= 16 * 1024 * 1024 else {
                throw ReplyFailure("The agent returned a message too large to display. Check the session before sending again.")
            }
            let data = output.fileHandleForReading.availableData
            if data.isEmpty { eof = true } else { buffer.append(data) }
        }
    }

    func failure(fallback: String) -> ReplyFailure {
        _ = errorGroup.wait(timeout: .now() + 0.15)
        lock.lock()
        let description = String(decoding: errorTail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        lock.unlock()
        return ReplyFailure(description.isEmpty ? fallback : String(description.suffix(450)))
    }

    func close() {
        endInput()
        timeout.cancel()
        // On success stdin EOF lets stop hooks and session persistence finish before shutdown.
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [process] in Self.stop(process) }
    }

    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}
