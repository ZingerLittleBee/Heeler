import Foundation
import Observation

/// The only application-level writer for Attach input. Keyboard input, terminal
/// controls, reviewed Paste, and Snippets all cross this boundary so session
/// ownership applies consistently.
@MainActor
@Observable
package final class TerminalInputController {
    package init() {}

    package struct SessionGeneration: Sendable, Hashable {
        fileprivate let value: UInt64
    }

    package struct PasteReview: Sendable, Equatable {
        package let lineCount: Int
        package let characterCount: Int
        package let preview: String

        package init(lineCount: Int, characterCount: Int, preview: String) {
            self.lineCount = lineCount
            self.characterCount = characterCount
            self.preview = preview
        }
    }

    package enum PasteRequestResult: Sendable, Equatable {
        case inserted
        case requiresReview(PasteReview)
        case rejected
        case blocked

        package var requiresReview: Bool {
            if case .requiresReview = self { true } else { false }
        }
    }

    package private(set) var liveGeneration: SessionGeneration?
    package private(set) var pendingPaste: PasteReview?
    package private(set) var pasteErrorMessage: String?
    /// A retained terminal remains readable while its Host is unproven.
    /// Input during that interval is rejected, never held for reconnection.
    package var isEnabled = true {
        didSet {
            if !isEnabled { discardPendingScroll?() }
            if isEnabled, let readyGeneration { sessionDidBecomeLive(readyGeneration) }
        }
    }

    /// Submitted messages for this Attach session. Reset whenever the live
    /// writer is replaced, so entries cannot outlive the session they describe.
    package let userMessageIndex = AttachUserMessageIndex()

    private var nextGeneration: UInt64 = 0
    private var writer: ((Data) -> Void)?
    private var acknowledgedWriter: (@Sendable (Data) async throws -> Void)?
    private var tmuxSend: TmuxAttachSend?
    /// Set for a session whose server pastes for it (Rex): pastes and
    /// multiline Snippets go there as text, never framed here.
    private var paster: TerminalAttachPaster?
    private var scroller: ((Data, Int) -> Void)?
    private var discardPendingScroll: (() -> Void)?
    private var pendingPasteText: String?
    /// Captured when the paste is requested rather than read again at confirm
    /// time: the review sheet is what the user is looking at, so the framing
    /// they agreed to is the framing that was true when they were shown it.
    private var pendingPasteIsBracketed = false
    /// A channel can own a writer before the Attach client is ready for input.
    private var readyGeneration: SessionGeneration?
    /// The session whose Attach said its first paint is in.
    private var paintedGeneration: SessionGeneration?
    private var heldInsertion = ""
    private enum SessionMilestone {
        case ready
        case painted
    }
    @ObservationIgnored private var sessionWaiters:
        [UUID: (milestone: SessionMilestone, continuation: CheckedContinuation<Void, Never>)] = [:]

    package var canConfirmPaste: Bool {
        isEnabled && writer != nil && pendingPasteText != nil
    }

    /// The session, once its Attach has produced output and can take input.
    package var readySession: SessionGeneration? {
        readyGeneration == liveGeneration ? readyGeneration : nil
    }

    /// The session, once its modes can be believed: a herdr-core paint turns them
    /// all off before it sets the program's, and output alone says only that it began.
    package var paintedSession: SessionGeneration? {
        paintedGeneration == liveGeneration ? paintedGeneration : nil
    }

    @discardableResult
    package func beginSession(
        writer: @escaping (Data) -> Void,
        scroller: ((Data, Int) -> Void)? = nil,
        discardPendingScroll: (() -> Void)? = nil,
        acknowledgedWriter: (@Sendable (Data) async throws -> Void)? = nil,
        tmuxSend: TmuxAttachSend? = nil,
        paster: TerminalAttachPaster? = nil
    ) -> SessionGeneration {
        self.discardPendingScroll?()
        nextGeneration &+= 1
        let generation = SessionGeneration(value: nextGeneration)
        liveGeneration = generation
        readyGeneration = nil
        paintedGeneration = nil
        userMessageIndex.reset()
        self.writer = writer
        self.acknowledgedWriter = acknowledgedWriter
        self.tmuxSend = tmuxSend
        self.paster = paster
        self.scroller = scroller
        self.discardPendingScroll = discardPendingScroll
        return generation
    }

    package func endSession(_ generation: SessionGeneration, preservingPendingPaste: Bool = false) {
        guard generation == liveGeneration else { return }
        discardPendingScroll?()
        discardPendingScroll = nil
        liveGeneration = nil
        readyGeneration = nil
        paintedGeneration = nil
        writer = nil
        acknowledgedWriter = nil
        tmuxSend = nil
        paster = nil
        scroller = nil
        userMessageIndex.reset()
        if !preservingPendingPaste {
            cancelPaste()
        }
    }

    /// Synchronously removes the predecessor Attach's input capabilities when
    /// replacement is scheduled. A reviewed Paste belongs to the surrounding
    /// interaction, so it remains pending for the replacement session.
    package func detachSessionForReplacement() {
        discardPendingScroll?()
        discardPendingScroll = nil
        liveGeneration = nil
        readyGeneration = nil
        paintedGeneration = nil
        writer = nil
        acknowledgedWriter = nil
        tmuxSend = nil
        paster = nil
        scroller = nil
        userMessageIndex.reset()
    }

    /// Returns once a session is ready, or the caller is cancelled.
    package func untilSessionIsReady() async {
        guard readySession == nil else { return }
        await untilSession(reaches: .ready)
    }

    /// Returns once a session's first paint is in, or the caller is cancelled.
    package func untilSessionHasPainted() async {
        guard paintedSession == nil else { return }
        await untilSession(reaches: .painted)
    }

    private func untilSession(reaches milestone: SessionMilestone) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    sessionWaiters[id] = (milestone, continuation)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.sessionWaiters.removeValue(forKey: id)?.continuation.resume()
            }
        }
    }

    private func resumeSessionWaiters(at milestone: SessionMilestone) {
        for (id, waiter) in sessionWaiters where waiter.milestone == milestone {
            sessionWaiters[id] = nil
            waiter.continuation.resume()
        }
    }

    /// Writes `data` on `generation`'s session and returns once it has left.
    /// Throws `TerminalAttachInputError.sessionEnded` when that session is gone
    /// and nothing was written, or what the session's write threw. Nothing is
    /// indexed: the caller records its own message once it is submitted.
    package func writeAcknowledged(_ data: Data, generation: SessionGeneration) async throws {
        guard generation == liveGeneration, let acknowledgedWriter else {
            throw TerminalAttachInputError.sessionEnded
        }
        try await acknowledgedWriter(data)
    }

    /// Checked Send's control-client surface on `generation`'s tmux Attach, or nil
    /// once that session is gone or on another Server Kind.
    package func tmuxSend(for generation: SessionGeneration) -> TmuxAttachSend? {
        generation == liveGeneration ? tmuxSend : nil
    }

    /// Sends ordinary terminal bytes if a live Attach session exists.
    /// Returns whether the bytes reached a live writer. Empty payloads and a
    /// missing session are no-ops and return false.
    @discardableResult
    package func send(_ data: Data) -> Bool {
        guard isEnabled, let writer, !data.isEmpty else { return false }
        write(data, using: writer, source: .keystroke)
        return true
    }

    /// Inserts Composer text into the live Attach PTY without submitting.
    /// Indexed as a composer insertion: embedded newlines are content, and a
    /// later Escape key cancels this pending line.
    @discardableResult
    package func insertComposerDraft(_ text: String) -> Bool {
        guard isEnabled, let writer, !text.isEmpty else { return false }
        write(Data(text.utf8), using: writer, source: .composerInsert)
        return true
    }

    /// The Esc quick key. Distinct from a raw `0x1B` that may start CSI/SS3.
    @discardableResult
    package func sendEscapeKey() -> Bool {
        guard isEnabled, let writer else { return false }
        write(Data([0x1B]), using: writer, source: .escapeKey)
        return true
    }

    /// The Esc quick key, returning once the byte has left. Indexed as
    /// `.escapeKey` only after that, so a session that ended first records nothing.
    @discardableResult
    package func sendEscapeKeyAcknowledged() async -> Bool {
        guard isEnabled, let generation = liveGeneration else { return false }
        do {
            try await writeAcknowledged(Data([0x1B]), generation: generation)
        } catch {
            return false
        }
        userMessageIndex.observeOutgoing(Data([0x1B]), source: .escapeKey)
        return true
    }

    /// Touch scrolling is deliberately separate from reliable terminal input.
    /// The live session can coalesce and shed stale momentum without changing
    /// keyboard, Paste, or Snippet delivery semantics.
    package func scroll(_ sequence: Data, rows: Int) {
        guard isEnabled, !sequence.isEmpty, rows > 0 else { return }
        scroller?(sequence, rows)
    }

    /// Sends a Snippet's text. It never carries a submit byte of its own — a
    /// Snippet is stored with carriage returns already collapsed to line feeds
    /// (see `Snippet.make`) — and multiline text is framed as a paste so the
    /// remote application reads it as one block rather than a run of keys.
    ///
    /// Unlike Paste, there is no review step: the user wrote this text, named
    /// it, and can see it on the button they just tapped.
    @discardableResult
    package func insertSnippet(_ text: String, bracketedPaste: Bool) -> Bool {
        guard isEnabled, let writer, !text.isEmpty,
            TerminalTextSafety.containsOnlySafeScalars(text)
        else { return false }
        let needsPasteFraming = TerminalTextSafety.requiresBracketedPaste(text)
        if let paster, needsPasteFraming {
            guard paster.refusal(text) == nil else { return false }
            paste(text, using: paster, bracketed: bracketedPaste, source: .snippet)
            return true
        }
        write(
            TerminalBracketedPaste.encode(
                text, bracketed: bracketedPaste && needsPasteFraming),
            using: writer,
            source: .snippet)
        return true
    }

    /// Types a password into the live session for the program asking for it.
    /// Never submits: the user presses Return themselves, after seeing what
    /// the screen says, so a password cannot run as a command at a shell
    /// prompt the detection misread. Any control character is refused, line
    /// breaks above all, since one would submit it.
    ///
    /// The bytes go straight to the writer rather than through `write`: the
    /// message index records keystrokes as submitted text, and a password is
    /// not a message.
    @discardableResult
    package func insertSecret(_ text: String) -> Bool {
        guard isEnabled, let writer, !text.isEmpty,
            text.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control })
        else { return false }
        writer(Data(text.utf8))
        return true
    }

    /// Changes returns to a rebuilding Attach. Keep its single-line reference
    /// until the client produces output, then use the same writer as Snippets.
    /// Ordinary Snippets still require a writer and never enter this holding path.
    @discardableResult
    package func insertReferenceWhenLive(_ text: String) -> Bool {
        guard isEnabled, !text.isEmpty,
            text.unicodeScalars.allSatisfy({
                !CharacterSet.controlCharacters.contains($0)
                    && !CharacterSet.newlines.contains($0)
            })
        else { return false }
        if let readyGeneration, readyGeneration == liveGeneration {
            return insertSnippet(text, bracketedPaste: false)
        }
        heldInsertion += text
        return true
    }

    package func sessionDidBecomeLive(_ generation: SessionGeneration) {
        guard generation == liveGeneration else { return }
        readyGeneration = generation
        guard isEnabled else { return }
        let text = heldInsertion
        heldInsertion = ""
        if !text.isEmpty { insertSnippet(text, bracketedPaste: false) }
        resumeSessionWaiters(at: .ready)
    }

    package func sessionDidPaint(_ generation: SessionGeneration) {
        guard generation == liveGeneration, paintedGeneration != generation else { return }
        paintedGeneration = generation
        resumeSessionWaiters(at: .painted)
    }

    /// Only a departure discards text; ending or replacing a pipeline keeps it.
    package func discardHeldInsertion() {
        heldInsertion = ""
    }

    @discardableResult
    package func requestPaste(_ text: String, bracketedPaste: Bool = false) -> PasteRequestResult {
        pasteErrorMessage = nil
        guard isEnabled, writer != nil else { return .blocked }
        guard TerminalTextSafety.containsOnlySafeScalars(text) else {
            cancelPaste()
            pasteErrorMessage = String(localized: "The clipboard contains unsafe terminal control characters.")
            return .rejected
        }
        if let paster, let refusal = paster.refusal(text) {
            cancelPaste()
            pasteErrorMessage = refusal
            return .rejected
        }
        guard TerminalTextSafety.isMultiline(text) else {
            if !text.isEmpty, let paster {
                paste(text, using: paster, bracketed: false, source: .paste)
            } else if !text.isEmpty, let writer {
                write(Data(text.utf8), using: writer, source: .paste)
            }
            return .inserted
        }

        let review = PasteReview(
            lineCount: Self.lineCount(text),
            characterCount: text.count,
            preview: Self.preview(text))
        pendingPasteText = text
        pendingPasteIsBracketed = bracketedPaste
        pendingPaste = review
        return .requiresReview(review)
    }

    @discardableResult
    package func confirmPaste() -> Bool {
        guard canConfirmPaste, let writer, let text = pendingPasteText else { return false }
        if let paster {
            paste(text, using: paster, bracketed: pendingPasteIsBracketed, source: .paste)
            cancelPaste()
            return true
        }
        // Reviewed text is still multiline text: without framing its newlines
        // reach the pane as separate key events, which is the very thing the
        // review sheet leaves the user unable to prevent.
        write(
            TerminalBracketedPaste.encode(text, bracketed: pendingPasteIsBracketed),
            using: writer,
            source: .paste)
        cancelPaste()
        return true
    }

    package func cancelPaste() {
        pendingPasteText = nil
        pendingPasteIsBracketed = false
        pendingPaste = nil
    }

    package func clearPasteError() {
        pasteErrorMessage = nil
    }

    /// Records a Composer `agent.prompt` delivery against `generation`.
    /// Drops the write if that session is no longer live, so a reconnect
    /// cannot inherit a predecessor's jump target.
    package func recordSubmitted(_ text: String, generation: SessionGeneration) {
        guard generation == liveGeneration else { return }
        userMessageIndex.record(submitted: text)
    }

    private func write(
        _ data: Data,
        using writer: (Data) -> Void,
        source: AttachUserMessageIndex.OutgoingSource
    ) {
        userMessageIndex.observeOutgoing(data, source: source)
        writer(data)
    }

    /// Hands `text` to the server's own paste, whole and unframed. The index
    /// reads it as the other Server Kinds send it, with the framing the view's
    /// modes asked for, though only the server frames what the program gets.
    private func paste(
        _ text: String,
        using paster: TerminalAttachPaster,
        bracketed: Bool,
        source: AttachUserMessageIndex.OutgoingSource
    ) {
        userMessageIndex.observeOutgoing(TerminalBracketedPaste.encode(text, bracketed: bracketed), source: source)
        paster.paste(text)
    }

    private static func lineCount(_ text: String) -> Int {
        var count = 1
        var previousWasCarriageReturn = false
        for scalar in text.unicodeScalars {
            if scalar.value == 0x0A {
                if !previousWasCarriageReturn { count += 1 }
            } else if scalar.value == 0x0D {
                count += 1
            }
            previousWasCarriageReturn = scalar.value == 0x0D
        }
        return count
    }

    private static func preview(_ text: String) -> String {
        let limit = 2_000
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "…"
    }
}
