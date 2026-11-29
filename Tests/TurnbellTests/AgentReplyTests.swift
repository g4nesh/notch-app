import Foundation
import Testing
import NotchCore
@testable import Turnbell

private let replyTestID = "ede73ae2-beab-45cc-bfd3-a36d653f5859"
private let replyPrompt = "Continue this result.\nInclude the literal text --help and $(example)."

private func withReplyClient(_ source: AgentSource, script: String,
                             body: (CompletionEvent, URL) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("client")
    try ("#!/usr/bin/python3\n" + script).write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let event = CompletionEvent(id: UUID(), source: source, project: "Test", finishedAt: Date(),
                                summary: nil, sessionID: replyTestID, workingDirectory: root.path)
    try body(event, executable)
}

@Test func codexConfirmsOriginalThreadBeforeInputAndMatchesFinalTurn() throws {
    let script = #"""
import json, os, sys
def read():
    return json.loads(sys.stdin.readline())
def send(obj):
    print(json.dumps(obj), flush=True)
assert sys.argv[1:] == ["app-server","--stdio"]
assert read()["method"] == "initialize"
send({"id":1,"result":{}})
assert read()["method"] == "initialized"
resume = read()
thread = resume["params"]["threadId"]
assert thread == os.environ["NOTCH_REPLY_SESSION_ID"] and os.environ["NOTCH_REPLY_PROVIDER"] == "codex"
send({"id":2,"result":{"thread":{"id":thread,"status":{"type":"idle"}}}})
request = read()
assert request["params"]["threadId"] == thread
assert request["params"]["input"][0]["text"] == os.environ["EXPECTED"]
send({"id":3,"result":{"turn":{"id":"our-turn"}}})
def item(t,phase,text):
    send({"method":"item/completed","params":{"threadId":thread,"turnId":t,"item":{"type":"agentMessage","phase":phase,"text":text}}})
item("other-turn",None,"ignore unrelated")
item("our-turn","commentary","ignore progress")
item("our-turn","final_answer","Same thread reply")
send({"method":"turn/completed","params":{"threadId":thread,"turn":{"id":"our-turn","status":"completed","items":[]}}})
"""#
    try withReplyClient(.codex, script: script) { event, executable in
        let text = try AgentReply.run(replyPrompt, for: event, executable: executable, requestID: UUID(),
                                      environment: ["EXPECTED": replyPrompt])
        #expect(text.text == "Same thread reply")
        #expect(text.receiptID == stableID(["codex", replyTestID, "our-turn"]))
    }
}

@Test func codexRejectsMismatchedResumeWithoutSubmittingFollowUp() throws {
    let script = #"""
import json, os, sys
def next_message():
    return json.loads(sys.stdin.readline())
next_message()
print('{"id":1,"result":{}}', flush=True)
next_message()
next_message()
print('{"id":2,"result":{"thread":{"id":"different"}}}', flush=True)
if sys.stdin.readline():
    open("sent-by-mistake","w").close()
"""#
    try withReplyClient(.codex, script: script) { event, executable in
        #expect(throws: ReplyFailure.self) {
            try AgentReply.run(replyPrompt, for: event, executable: executable, requestID: UUID(), environment: [:])
        }
        #expect(!FileManager.default.fileExists(atPath: executable.deletingLastPathComponent()
            .appendingPathComponent("sent-by-mistake").path))
    }
}

@Test func claudeResumesByIDInOriginalFolderWithLiteralStdin() throws {
    let script = #"""
import json, os, sys, uuid
args=sys.argv[1:]
session=os.environ["NOTCH_REPLY_SESSION_ID"]
assert args == ["--print","--resume",session,"--output-format","json"]
assert os.environ["NOTCH_REPLY_PROVIDER"] == "claude"
assert str(uuid.UUID(os.environ["NOTCH_REPLY_ID"])) == os.environ["EXPECTED_ID"]
assert os.path.samefile(os.getcwd(),os.path.dirname(__file__))
assert sys.stdin.read() == os.environ["EXPECTED"]
print(json.dumps({"type":"result","session_id":session,"is_error":False,"subtype":"success","result":"Actual answer"}))
"""#
    try withReplyClient(.claude, script: script) { event, executable in
        let id = UUID()
        let result = try AgentReply.run(replyPrompt, for: event, executable: executable, requestID: id,
            environment: ["EXPECTED": replyPrompt, "EXPECTED_ID": id.uuidString.lowercased()])
        #expect(result.text == "Actual answer")
        #expect(result.receiptID == id)
    }
}

@Test func claudeDoesNotReportAnErrorResultAsACompletion() throws {
    try withReplyClient(.claude, script: #"import sys; sys.stdin.read(); print('{"type":"result","subtype":"error","is_error":true,"result":"Sign in to continue."}')"#) { event, executable in
        #expect(throws: ReplyFailure.self) {
            try AgentReply.run(replyPrompt, for: event, executable: executable, requestID: UUID(), environment: [:])
        }
    }
}

@Test func anOpenWriterGetsOneQueuedSubmissionWithoutStartingANewThread() throws {
    let script = #"""
import json, os, sys
def read(): return json.loads(sys.stdin.readline())
def send(o): print(json.dumps(o), flush=True)
assert read()["method"] == "initialize"
send({"id":1,"result":{}})
assert read()["method"]=="initialized"
assert read()["method"]=="thread/resume"
send({"id":2,"error":{"code":-32600,"message":"thread already has an active writer"}})
request=read()
assert request["method"]=="thread/queue/add"
params=request["params"]
assert params["threadId"]==os.environ["NOTCH_REPLY_SESSION_ID"]
assert params["input"][0]["text"]==os.environ["EXPECTED"]
send({"id":5,"result":{"queuedSubmission":{"id":"queued-id","clientUserMessageId":params["clientUserMessageId"]}}})
"""#
    try withReplyClient(.codex, script: script) { event, binary in
        let receipt = UUID()
        do {
            _ = try AgentReply.run(replyPrompt, for: event, executable: binary, requestID: receipt,
                environment: ["EXPECTED": replyPrompt, "CODEX_HOME": binary.deletingLastPathComponent().path])
            Issue.record("A queued message was presented as an answer.")
        } catch let ack as ReplyQueued {
            #expect(ack.id == receipt)
            #expect(ack.submissionID == "queued-id")
        }
    }
}

@Test func aQueuedAnswerMustBelongToTheAcceptedUserMessage() throws {
    func turn(_ id: String, _ body: String) -> [String: Any] {
        ["id": id + "-turn", "status": "completed", "items": [
            ["type": "userMessage", "clientId": id],
            ["type": "agentMessage", "phase": "commentary", "text": "working"],
            ["type": "agentMessage", "phase": "final_answer", "text": body]
        ]]
    }
    let different = turn("other", "A different follow-up")
    #expect(try CodexQueue.matchingAnswer(["data": [different]], clientID: "queued") == nil)
    let same = turn("queued", "Exact result")
    let result = try CodexQueue.matchingAnswer(["data": [different, same]], clientID: "queued")
    #expect(result?.turnID == "queued-turn")
    #expect(result?.text == "Exact result")
}
