import Foundation
import NotchCore

/// Acknowledged by Codex's persistent submission queue. This is a delivery receipt,
/// not an agent answer; its client-generated ID follows the user message into history.
struct ReplyQueued: Error {
    let id: UUID
    var submissionID: String? = nil
}

extension AgentReply {
    static func waitForQueued(_ queued: ReplyQueued, in event: CompletionEvent) async throws -> String {
        guard event.source == .codex, let id = UUID(uuidString: event.sessionID ?? ""),
              let binary = executable(for: .codex) else { throw ReplyFailure("Cannot locate the queued Codex conversation.") }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let answer = try CodexQueue.observe(queued, session: id.uuidString.lowercased(),
                        executable: binary, environment: ProcessInfo.processInfo.environment)
                    let receipt = stableID(["codex", id.uuidString.lowercased(), answer.turnID])
                    try? ReplyReceipt.storeIfNeeded(id: receipt, for: event, result: answer.text)
                    continuation.resume(returning: answer.text)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}

enum CodexQueue {
    static let initialization: [String: Any] = ["id": 1, "method": "initialize", "params": [
        "clientInfo": ["name": "notch_reply", "version": "1"], "capabilities": ["experimentalApi": true]
    ]]

    static func enqueue(_ text: String, session: String, clientID: UUID, child: ReplyProcess) throws -> ReplyQueued {
        let id = clientID.uuidString.lowercased()
        let message = try rpc(child, id: 5, method: "thread/queue/add", params: [
            "threadId": session, "clientUserMessageId": id, "input": [["type": "text", "text": text]]
        ])
        guard let accepted = message["queuedSubmission"] as? [String: Any],
              accepted["clientUserMessageId"] as? String == id, let submission = accepted["id"] as? String else {
            throw ReplyFailure("Codex did not confirm queue delivery. Check the session before sending again.")
        }
        return ReplyQueued(id: clientID, submissionID: submission)
    }

    static func observe(_ queued: ReplyQueued, session: String, executable: URL, environment: [String: String],
                        pollInterval: TimeInterval = 2) throws -> (text: String, turnID: String) {
        let child = try ReplyProcess(executable: executable, arguments: ["app-server", "--stdio"], cwd: nil, environment: environment)
        defer { child.close() }
        try child.send(initialization)
        _ = try response(child, id: 1)
        try child.send(["method": "initialized"])
        let deadline = Date().addingTimeInterval(3600)
        var nextResume = Date()
        let id = queued.id.uuidString.lowercased()
        while Date() < deadline {
            let listing = try rpc(child, id: 6, method: "thread/queue/list", params: ["threadId": session])
            let entries = listing["data"] as? [[String: Any]] ?? []
            if let pending = entries.first(where: { $0["clientUserMessageId"] as? String == id }) {
                if Date() >= nextResume, let submission = pending["id"] as? String {
                    // If the owner closed after accepting the message, resume its existing
                    // queued submission by ID. Never re-submit the prompt or consume another one.
                    nextResume = Date().addingTimeInterval(15)
                    let resumed = try? rpc(child, id: 7, method: "thread/resume",
                        params: ["threadId": session, "excludeTurns": true])
                    if let thread = resumed?["thread"] as? [String: Any],
                       thread["id"] as? String == session, (thread["status"] as? [String: Any])?["type"] as? String == "idle" {
                        _ = try? rpc(child, id: 8, method: "thread/queue/start",
                            params: ["threadId": session, "queuedSubmissionId": submission])
                    }
                }
            } else {
                let history = try rpc(child, id: 9, method: "thread/turns/list",
                    params: ["threadId": session, "sortDirection": "desc", "limit": 16, "itemsView": "full"])
                if let result = try matchingAnswer(history, clientID: id) { return result }
            }
            Thread.sleep(forTimeInterval: pollInterval)
        }
        throw ReplyFailure("The follow-up was accepted. Waiting for its result timed out.")
    }

    static func matchingAnswer(_ history: [String: Any], clientID: String) throws -> (text: String, turnID: String)? {
        for turn in history["data"] as? [[String: Any]] ?? [] {
            let items = turn["items"] as? [[String: Any]] ?? []
            guard items.contains(where: { $0["type"] as? String == "userMessage" && $0["clientId"] as? String == clientID }),
                  let id = turn["id"] as? String else { continue }
            switch turn["status"] as? String {
            case "failed", "interrupted": throw ReplyFailure("The queued follow-up stopped before completing.")
            case "completed":
                let last = items.last { $0["type"] as? String == "agentMessage" && $0["phase"] as? String != "commentary" }
                guard let text = last?["text"] as? String, !text.isEmpty else {
                    throw ReplyFailure("The queued follow-up finished without a text response.")
                }
                return (text, id)
            default: return nil
            }
        }
        return nil
    }

    private static func rpc(_ child: ReplyProcess, id: Int, method: String, params: [String: Any]) throws -> [String: Any] {
        try child.send(["id": id, "method": method, "params": params])
        return try response(child, id: id)
    }

    private static func response(_ child: ReplyProcess, id: Int) throws -> [String: Any] {
        while let message = try child.nextMessage() {
            if let requestID = message["id"], message["method"] != nil {
                try child.send(["id": requestID, "error": ["code": -32601, "message": "Interactive client required."]])
                continue
            }
            guard message["id"] as? Int == id else { continue }
            if let result = message["result"] as? [String: Any] { return result }
            let reason = (message["error"] as? [String: Any])?["message"] as? String
            throw ReplyFailure(String((reason ?? "Codex could not read the queued turn.").prefix(450)))
        }
        throw child.failure(fallback: "Codex closed while checking the follow-up.")
    }
}
