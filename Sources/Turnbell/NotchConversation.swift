import AppKit
import NotchCore
import SwiftUI

/// A draft belongs to a specific finished turn. A send lock belongs to the provider
/// session, so reopening another turn from that session cannot send twice.
@MainActor
final class NotchConversationModel: ObservableObject {
    struct Entry {
        var draft = ""
        var result: CompletionEvent?
        var question: String?
        var answer: String?
        var error: String?
        var resolving = false
        var sending = false
        var queuedID: UUID?
    }

    @Published private var entries: [UUID: Entry] = [:]
    @Published private var busySessions: Set<String> = []
    @Published private var activeSessions: Set<String> = []
    private var history: [CompletionEvent] = []
    private var selected: CompletionEvent?
    private let deliver: (String, CompletionEvent) async throws -> String
    private let waitForQueued: (ReplyQueued, CompletionEvent) async throws -> String
    private let resolve: (CompletionEvent) async -> CompletionEvent

    init(send: @escaping (String, CompletionEvent) async throws -> String = AgentReply.send,
         waitForQueued: @escaping (ReplyQueued, CompletionEvent) async throws -> String = AgentReply.waitForQueued,
         resolve: @escaping (CompletionEvent) async -> CompletionEvent = LegacyResult.resolve) {
        self.deliver = send
        self.waitForQueued = waitForQueued
        self.resolve = resolve
    }

    func open(_ event: CompletionEvent) {
        selected = event
        if var existing = entries[event.id] {
            guard !existing.sending, existing.queuedID == nil, !existing.resolving,
                  existing.result?.id != event.id else { return }
            // Explicitly selecting an older row again returns to its own result.
            existing.result = event
            existing.question = nil
            existing.answer = nil
            entries[event.id] = existing
        } else {
            entries[event.id] = Entry(result: event)
        }
        guard (event.workingDirectory == nil || event.summary == nil),
              UUID(uuidString: event.sessionID ?? "") != nil else { return }
        entries[event.id]?.resolving = true
        Task {
            let resolved = await resolve(event)
            if entries[event.id]?.result?.id == resolved.id {
                entries[event.id]?.result = resolved
            }
            entries[event.id]?.resolving = false
        }
    }

    func close() { selected = nil }

    func update(history incoming: [CompletionEvent]) {
        let seen = Set(history.map(\.id))
        history = incoming
        guard let selected, let key = sessionKey(selected) else { return }
        let entry = entries[selected.id]
        // A second turn in the same session can finish while our message is
        // queued. The receipt waiter correlates the exact submitted message.
        guard entry?.sending != true, entry?.queuedID == nil else { return }
        let displayed = entry?.result ?? selected
        guard let next = incoming.first(where: { sessionKey($0) == key && !seen.contains($0.id) &&
            $0.finishedAt >= displayed.finishedAt && $0.id != selected.id }) else { return }
        // An old row stays on the exact result the person picked until a newer
        // completion arrives for this same provider and session while it is open.
        entries[selected.id]?.result = next
        if ResultText.excerpt(entries[selected.id]?.answer) != next.summary {
            entries[selected.id]?.answer = nil
            entries[selected.id]?.question = nil
        }
    }

    func entry(_ event: CompletionEvent) -> Entry { entries[event.id] ?? Entry(result: event) }

    func draft(_ value: String, for event: CompletionEvent) {
        guard entries[event.id]?.sending != true else { return }
        entries[event.id, default: Entry(result: event)].draft = value
        if entries[event.id]?.error != nil { entries[event.id]?.error = nil }
    }

    func update(active: [ActivitySession]) {
        let keys = Set(active.compactMap { session in
            UUID(uuidString: session.sessionID).map { session.source.rawValue + "/" + $0.uuidString }
        })
        if activeSessions != keys { activeSessions = keys }
    }

    func working(_ event: CompletionEvent) -> Bool {
        sessionKey(event).map { activeSessions.contains($0) } ?? false
    }

    func busy(_ event: CompletionEvent) -> Bool {
        sessionKey(event).map { busySessions.contains($0) } ?? false
    }

    func send(_ event: CompletionEvent) {
        let state = entry(event)
        let target = state.result ?? event
        let prompt = state.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !working(target), AgentReply.canReply(to: target), let key = sessionKey(target),
              busySessions.insert(key).inserted else { return }
        entries[event.id]?.sending = true
        entries[event.id]?.error = nil
        if state.queuedID != nil { entries[event.id]?.question = nil }
        entries[event.id]?.queuedID = nil

        Task {
            defer {
                busySessions.remove(key)
                entries[event.id]?.sending = false
            }
            do {
                let response: String
                do {
                    response = try await deliver(prompt, target)
                } catch let receipt as ReplyQueued {
                    entries[event.id]?.queuedID = receipt.id
                    entries[event.id]?.question = prompt
                    entries[event.id]?.answer = nil
                    entries[event.id]?.draft = ""
                    response = try await waitForQueued(receipt, target)
                }
                entries[event.id]?.queuedID = nil
                entries[event.id]?.answer = String(response.prefix(8000))
                entries[event.id]?.question = prompt
                entries[event.id]?.draft = ""
            } catch {
                entries[event.id]?.error = error.localizedDescription
            }
        }
    }

    private func sessionKey(_ event: CompletionEvent) -> String? {
        guard let value = event.sessionID, let uuid = UUID(uuidString: value) else { return nil }
        return event.source.rawValue + "/" + uuid.uuidString
    }
}

struct NotchConversationView: View {
    @Environment(\.notchAccent) private var accent
    let event: CompletionEvent
    let layout: NotchLayout
    @ObservedObject var model: NotchConversationModel
    let back: () -> Void
    let dismiss: () -> Void

    private let muted = Color(white: 0.65)
    private var entry: NotchConversationModel.Entry { model.entry(event) }
    private var result: CompletionEvent { entry.result ?? event }
    private var answer: String? { entry.answer ?? result.summary }
    private var canResume: Bool { AgentReply.canReply(to: result) }
    private var sending: Bool { model.busy(event) }
    private var active: Bool { model.working(event) }
    private var canSend: Bool {
        canResume && !sending && !active && !entry.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    NotchAgentMark(source: event.source, size: 13)
                    Text(event.source.displayName)
                        .font(.system(size: 11, weight: .medium))
                }.frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: layout.headerCameraWidth)
                Text(result.finishedAt, format: .dateTime.hour().minute())
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(muted).frame(maxWidth: .infinity, alignment: .trailing)
            }.frame(height: layout.headerRowHeight)
                .padding(.top, layout.headerTopInset)

            HStack(spacing: 8) {
                iconButton("chevron.left", "Back to activity", back)
                Text(event.project)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 5)
                iconButton("xmark", "Close", dismiss)
            }.frame(height: 35)

            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    if let question = entry.question {
                        Text(verbatim: question)
                            .font(.system(size: 11)).foregroundStyle(muted)
                            .textSelection(.enabled)
                            .padding(.vertical, 5).padding(.horizontal, 9)
                            .background(RoundedRectangle(cornerRadius: 7).fill(.white.opacity(0.07)))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    if entry.queuedID != nil {
                        Label(entry.sending ? "Queued in Codex" : "Accepted by Codex",
                              systemImage: entry.sending ? "clock" : "checkmark")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(muted)
                    } else if let answer, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(styled(answer))
                            .font(.system(size: 13)).lineSpacing(2)
                            .foregroundStyle(Color(white: 0.91)).textSelection(.enabled)
                    } else {
                        Text(entry.resolving ? "Looking up this result…" : "No result text was saved for this turn.")
                            .font(.system(size: 12)).foregroundStyle(muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: .infinity)

            if let error = entry.error {
                Text(verbatim: error)
                    .font(.system(size: 10)).foregroundStyle(Color(red: 0.98, green: 0.73, blue: 0.59))
                    .lineLimit(3).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                    .help(error)
            }
            if canResume {
                composer
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "text.bubble")
                    Text(entry.resolving ? "Finding the local session…" : "Reply is available after the next local turn in this project.")
                }
                .font(.system(size: 11)).foregroundStyle(muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 11)
            }
        }
        .padding(.horizontal, layout.attached ? 27 : 16).padding(.bottom, 13)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 5) {
            ZStack(alignment: .topLeading) {
                if entry.draft.isEmpty {
                    Text(sending || active ? "Session is working…" : "Reply to \(event.source.displayName)…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(white: 0.53))
                        .padding(.top, 1)
                        .allowsHitTesting(false)
                }
                NotchReplyEditor(text: Binding(get: { entry.draft }, set: { model.draft($0, for: event) }),
                                 editable: !entry.sending,
                                 send: { if canSend { model.send(event) } })
            }
            if sending {
                ProgressView().controlSize(.small)
                    .frame(width: 25, height: 25).accessibilityLabel("Waiting for \(event.source.displayName)")
            } else {
                Button { model.send(event) } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(canSend ? Color.black : Color(white: 0.53))
                        .frame(width: 25, height: 25)
                        .background(Circle().fill(canSend ? accent : Color(white: 0.17)))
                }
                .buttonStyle(.plain).disabled(!canSend)
                .help(active ? "Session is working" : "Send follow-up (⌘↩)")
                .accessibilityLabel("Send follow-up")
            }
        }
        .padding(.leading, 10).padding(.trailing, 7).padding(.vertical, 7)
        .frame(height: 51)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.09)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .padding(.top, 6)
    }

    private func styled(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    private func iconButton(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .frame(width: 23, height: 23).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(muted).accessibilityLabel(name).help(name)
    }
}

/// An AppKit text view makes Return a newline and ⌘Return a deliberate send,
/// including when the nonactivating panel is floating above a different app.
private struct NotchReplyEditor: NSViewRepresentable {
    @Environment(\.notchAccent) private var accent
    @Binding var text: String
    let editable: Bool
    let send: () -> Void

    final class Editor: NSTextView {
        var performSend: (() -> Void)?
        var shouldFocus = true

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, shouldFocus else { return }
            shouldFocus = false
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, window.canBecomeKey else { return }
                window.makeFirstResponder(self)
            }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if modifiers.contains(.command), event.keyCode == 36 || event.keyCode == 76 {
                performSend?()
                return true
            }
            if modifiers == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "a": selectAll(nil); return true
                case "c": copy(nil); return true
                case "v": pasteAsPlainText(nil); return true
                case "x": cut(nil); return true
                case "z": undoManager?.undo(); return true
                default: break
                }
            }
            return super.performKeyEquivalent(with: event)
        }

        override func keyDown(with event: NSEvent) {
            if event.modifierFlags.contains(.command), event.keyCode == 36 || event.keyCode == 76 {
                performSend?()
            } else {
                super.keyDown(with: event)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var owner: NotchReplyEditor
        init(_ owner: NotchReplyEditor) { self.owner = owner }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            owner.text = view.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        let editor = Editor(frame: scroll.bounds)
        editor.isRichText = false
        editor.drawsBackground = false
        editor.textColor = NSColor(white: 0.93, alpha: 1)
        editor.font = .systemFont(ofSize: 12.5)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainerInset = NSSize(width: 0, height: 1)
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.allowsUndo = true
        editor.setAccessibilityLabel("Follow-up message")
        editor.delegate = context.coordinator
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? Editor else { return }
        context.coordinator.owner = self
        editor.performSend = send
        editor.isEditable = editable
        editor.insertionPointColor = NSColor(accent)
        if editor.string != text { editor.string = text }
    }
}
