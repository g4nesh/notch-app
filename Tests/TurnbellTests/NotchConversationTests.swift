import Foundation
import Testing
@testable import Turnbell

private func finished(_ source: AgentSource = .codex, session: UUID, seconds: Double = 0) -> CompletionEvent {
    CompletionEvent(id: UUID(), source: source, project: "sample",
                    finishedAt: Date(timeIntervalSinceReferenceDate: 100 + seconds),
                    summary: "Result at \(seconds)", sessionID: session.uuidString,
                    workingDirectory: FileManager.default.temporaryDirectory.path)
}

@MainActor
private func waitFor(_ condition: () -> Bool) async throws {
    let limit = Date().addingTimeInterval(2)
    while !condition() && Date() < limit { try await Task.sleep(nanoseconds: 5_000_000) }
    try #require(condition())
}

@Test @MainActor func selectedRowFollowsOnlyNewTurnsOfItsOwnSession() {
    let session = UUID()
    let old = finished(session: session)
    let existing = finished(session: session, seconds: 5)
    let model = NotchConversationModel(send: { _, _ in "fixture" })
    model.update(history: [existing, old])
    model.open(old)
    model.update(history: [existing, old])
    #expect(model.entry(old).result?.id == old.id)

    let other = finished(.claude, session: session, seconds: 10)
    model.update(history: [other, existing, old])
    #expect(model.entry(old).result?.id == old.id)
    let new = finished(session: session, seconds: 12)
    model.update(history: [new, other, existing, old])
    #expect(model.entry(old).result?.id == new.id)
    model.close()
    let later = finished(session: session, seconds: 16)
    model.update(history: [later, new, other, existing, old])
    #expect(model.entry(old).result?.id == new.id)
    model.open(old)
    #expect(model.entry(old).result?.id == old.id)
}

private actor RecordedSend {
    var prompts: [String] = []
    var events: [UUID] = []
    private var pending: CheckedContinuation<String, Never>?

    func deliver(_ text: String, to event: CompletionEvent) async -> String {
        prompts.append(text)
        events.append(event.id)
        return await withCheckedContinuation { pending = $0 }
    }
    func finish() { pending?.resume(returning: "Second result"); pending = nil }
}

@Test @MainActor func followUpGuardsLiveWorkAndDuplicateSendsToSameAgent() async throws {
    let recorder = RecordedSend()
    let model = NotchConversationModel(send: { await recorder.deliver($0, to: $1) })
    let session = UUID()
    let event = finished(session: session)
    let otherRow = finished(session: session, seconds: 2)
    model.open(event)
    model.draft("  carry on\nin this session ", for: event)
    model.update(active: [ActivitySession(id: UUID(), source: .codex, project: "sample",
                                          sessionID: session.uuidString, startedAt: Date(), lastTool: nil)])
    model.send(event)
    #expect(!model.busy(event))
    model.update(active: [])
    model.send(event)
    model.open(otherRow)
    model.draft("other draft", for: otherRow)
    model.send(otherRow)
    #expect(model.busy(otherRow))

    // Both attempts above run before the first async transport has completed.
    let deadline = Date().addingTimeInterval(2)
    while await recorder.prompts.isEmpty && Date() < deadline {
        try await Task.sleep(nanoseconds: 5_000_000)
    }
    #expect(await recorder.prompts == ["carry on\nin this session"])
    #expect(await recorder.events == [event.id])
    await recorder.finish()
    try await waitFor { !model.busy(event) }
    #expect(model.entry(event).answer == "Second result")
    #expect(model.entry(event).draft.isEmpty)
    #expect(model.entry(otherRow).draft == "other draft")
}

@Test @MainActor func failedFollowUpKeepsFullDraftAndResolvedWorkspace() async throws {
    let id = UUID()
    var event = finished(.claude, session: id)
    let complete = event
    event.workingDirectory = nil
    event.summary = nil
    let model = NotchConversationModel(send: { _, target in
        #expect(target.workingDirectory == complete.workingDirectory)
        throw CocoaError(.fileNoSuchFile)
    }, resolve: { _ in complete })
    model.open(event)
    try await waitFor { !model.entry(event).resolving }
    #expect(model.entry(event).result?.id == event.id)
    model.draft("Try again\nwith coverage.", for: event)
    model.send(event)
    try await waitFor { model.entry(event).error != nil }
    #expect(model.entry(event).draft == "Try again\nwith coverage.")
    #expect(model.entry(event).answer == nil)
}

@Test @MainActor func normalizedCompletionReceiptKeepsTheInlineResponseAndQuestion() async throws {
    let body = "**Updated** the cache.\n- Finished all tests."
    let model = NotchConversationModel(send: { _, _ in body })
    let session = UUID()
    let event = finished(session: session)
    model.update(history: [event])
    model.open(event)
    model.draft("Update the cache", for: event)
    model.send(event)
    try await waitFor { model.entry(event).answer == body }
    var receipt = finished(session: session, seconds: 10)
    receipt.summary = "Updated the cache.\nFinished all tests."
    model.update(history: [receipt, event])
    #expect(model.entry(event).answer == body)
    #expect(model.entry(event).question == "Update the cache")
    let other = finished(session: session, seconds: 20)
    model.update(history: [other, receipt, event])
    #expect(model.entry(event).answer == nil)
    #expect(model.entry(event).result == other)
}

private actor QueuedSend {
    let id = UUID()
    var submissions = 0
    var observedIDs: [UUID] = []
    private var result: CheckedContinuation<String, Never>?

    func submit(_ prompt: String, to event: CompletionEvent) async throws -> String {
        submissions += 1
        throw ReplyQueued(id: id)
    }

    func wait(_ receipt: ReplyQueued, in event: CompletionEvent) async -> String {
        observedIDs = [receipt.id, event.id]
        return await withCheckedContinuation { result = $0 }
    }

    func finish() { result?.resume(returning: "Exact queued result"); result = nil }
}

@Test @MainActor func queuedCodexMessageStaysAcceptedAndWaitsForItsExactResult() async throws {
    let owner = QueuedSend()
    let model = NotchConversationModel(send: { try await owner.submit($0, to: $1) },
                                      waitForQueued: { await owner.wait($0, in: $1) })
    let session = UUID()
    let start = finished(session: session)
    let other = finished(session: session, seconds: 3)
    model.update(history: [start])
    model.open(start)
    model.draft("Review this edit", for: start)
    model.send(start)
    try await waitFor { model.entry(start).queuedID == owner.id }
    #expect(model.entry(start).question == "Review this edit")
    #expect(model.entry(start).draft.isEmpty)
    #expect(model.entry(start).answer == nil)

    // An owner's earlier turn can finish before the queued one. It must not
    // appear as the answer to our follow-up or release the send lock.
    model.update(history: [other, start])
    #expect(model.entry(start).result?.id == start.id)
    #expect(model.entry(start).question == "Review this edit")
    model.close()
    model.open(other)
    model.draft("A later draft", for: other)
    model.send(other)
    #expect(model.busy(other))
    model.open(start)
    #expect(model.entry(start).queuedID == owner.id)
    let deadline = Date().addingTimeInterval(2)
    while await owner.observedIDs.isEmpty && Date() < deadline {
        try await Task.sleep(nanoseconds: 5_000_000)
    }
    #expect(await owner.submissions == 1)
    #expect(await owner.observedIDs == [owner.id, start.id])
    await owner.finish()
    try await waitFor { !model.busy(start) }
    #expect(model.entry(start).queuedID == nil)
    #expect(model.entry(start).answer == "Exact queued result")
    #expect(model.entry(other).draft == "A later draft")
}

@Test @MainActor func missingQueuedResultKeepsDeliveryAcknowledgedAndClearsSubmittedDraft() async throws {
    let id = UUID()
    let model = NotchConversationModel(send: { _, _ in throw ReplyQueued(id: id) },
                                      waitForQueued: { _, _ in throw CocoaError(.fileNoSuchFile) })
    let event = finished(session: UUID())
    model.open(event)
    model.draft("Continue", for: event)
    model.send(event)
    try await waitFor { model.entry(event).error != nil }
    #expect(model.entry(event).queuedID == id)
    #expect(model.entry(event).draft.isEmpty)
    #expect(model.entry(event).answer == nil)
    #expect(model.entry(event).question == "Continue")
    #expect(!model.busy(event))
}
