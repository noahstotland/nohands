import Foundation
import NoHandsCore

/// The draft card (plan C4, decisions D1 and D4): the `SkillConsent` every skill run uses, inside a task and for a
/// spoken skill request outside one. A draft shows on a multi-line panel with its recipient, a countdown and a hint
/// line; voice edits go through the rewrite path with the compose rule in force; "send it" sends at once, "stop" sends
/// nothing. `confirm(what:)` asks for a spoken yes on the same panel.
///
/// What a send carries is always the text the overlay last confirmed it showed (`shownText`): with no panel on
/// screen nothing is sent. The logic lives in `DraftCardState`; this class runs its clock, its model calls and its
/// panel. While it `isOpen` the voice pipeline hands it speech first (`hear`), and a spoken stop calls `stop()`.
@MainActor public final class DraftCardConsent: SkillConsent {
    static let editFailedLine = "couldn't change it: say the change again, send it, or stop"

    private let overlay: any OverlayPresenting
    private let rewriter: @MainActor () -> (any TextRewriting)?
    private let attention: AttentionGate
    /// How often the countdown advances. Tests shorten it.
    var tick: Duration = .milliseconds(100)
    /// How long a spoken yes is waited for.
    var confirmTimeout: Duration = ConfirmAnswer.timeout

    private var card: DraftCardState?
    /// The text the overlay last said it put on screen; a send must carry exactly this.
    private var shownText: String?
    private var draftWait: CheckedContinuation<DraftAnswer, Never>?
    private var ticker: Task<Void, Never>?
    private var edit: Task<Void, Never>?
    private var confirming = false
    private var confirmWait: CheckedContinuation<Bool, Never>?
    private var confirmTimer: Task<Void, Never>?
    /// Bumped whenever a card or a question opens or closes, so a late tick, rewrite or cancel of an old one does nothing.
    private var generation = 0

    // Voice (plan P5), set by the pipeline.
    /// Says the card's yes question aloud when questions are spoken.
    public var onAsk: ((String) -> Void)?
    /// A draft's final text is on screen (shown, or rewritten): read it aloud when the user turned that on.
    public var onShowDraft: ((_ recipient: String?, _ text: String) -> Void)?
    /// NoHands' line now playing or just played. While it plays the countdown holds and a question's timeout waits.
    public var spokenLine: (@MainActor () -> SpokenLine?)?
    /// NoHands is speaking: the draft's countdown does not run.
    var speaking: Bool { spokenLine?().map { $0.end == nil } ?? false }

    /// `rewriter` is read at each edit, so a backend switch takes effect on the next one.
    public init(overlay: any OverlayPresenting, attention: AttentionGate = .off,
                rewriter: @escaping @MainActor () -> (any TextRewriting)?) {
        self.overlay = overlay; self.attention = attention; self.rewriter = rewriter
    }

    /// A draft or a question is up: the pipeline routes speech here first.
    public var isOpen: Bool { card != nil || confirming }

    // MARK: SkillConsent

    public func presentDraft(_ draft: SkillDraft, sendAfter: Duration?) async -> DraftAnswer {
        guard !Task.isCancelled else { stop(); return .cancel }
        guard draft.text.contains(where: { !$0.isWhitespace }) else { closeWriting(); return .cancel }
        if let open = card, open.phase == .writing, draftWait == nil {
            // L3 opened the card while writing: the final text takes its place, and the countdown starts now. The card
            // keeps the name it opened with (the contact), not the handle the call now holds.
            card = DraftCardState(recipient: open.recipient ?? draft.recipient, text: draft.text, sendAfter: sendAfter)
        } else {
            guard !isOpen else { return .cancel }   // one card at a time
            generation += 1
            card = DraftCardState(recipient: draft.recipient, text: draft.text, sendAfter: sendAfter)
        }
        guard render() else { finish(.cancel); return .cancel }
        if let card { onShowDraft?(card.recipient, card.text) }
        let gen = generation
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (wait: CheckedContinuation<DraftAnswer, Never>) in
                draftWait = wait
                startTicker()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.stop(generation: gen) }
        }
    }

    public func confirm(what: String) async -> Bool {
        guard !Task.isCancelled, !isOpen, overlay.showDraftCard(.confirm(what)) else { return false }
        confirming = true
        generation += 1
        onAsk?(what)
        let gen = generation, timeout = confirmTimeout, line = spokenLine
        let yes = await withTaskCancellationHandler {
            await withCheckedContinuation { (wait: CheckedContinuation<Bool, Never>) in
                confirmWait = wait
                confirmTimer = Task { [weak self] in
                    await AnswerTimer.wait(timeout, line: line)
                    guard !Task.isCancelled, let self, self.generation == gen else { return }
                    self.answerConfirm(false)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.stop(generation: gen) }
        }
        return yes && !Task.isCancelled
    }

    // MARK: Speech and stop

    /// Words the user said while the card is up. Returns the line for the utterance's row, or nil when no card or
    /// question is open (the words are not the card's). A question takes only a yes (with the attention word when one
    /// is set); anything else is a no. A draft ignores words that do not address NoHands when an attention word is on.
    public func hear(_ transcript: String) -> String? {
        if confirming {
            let yes = ConfirmAnswer.isYes(transcript, attention: attention)
            answerConfirm(yes)
            return yes ? "yes" : "not confirmed"
        }
        guard card != nil else { return nil }
        var words = transcript
        switch attention.check(transcript) {
        case .addressed(let rest): words = rest
        case .wordOnly, .notAddressed: return ""
        case .off: break
        }
        let shown: Bool
        switch card?.phase {
        case .countingDown?, .waiting?: shown = true
        default: shown = false
        }
        send(.heard(words))
        switch DraftReply.parse(words) {
        case .send: return shown ? "sending" : "wait for the draft"
        case .cancel: return "not sent"
        case .edit: return shown ? "rewriting" : "one change at a time"
        case .other: return DraftCardState.waitNote
        }
    }

    /// A spoken stop: the draft is not sent and the question is answered no, at once.
    public func stop() {
        if confirming { answerConfirm(false) }
        if card != nil { send(.stop) }
    }

    private func stop(generation gen: Int) {
        guard generation == gen else { return }
        stop()
    }

    // MARK: Writing (L3)

    /// Opens the card before its text is complete, for the writer to stream into (L3). Nothing can be sent while it
    /// writes; the `SkillRunner` call that follows (`presentDraft`) puts the final text on this same card and starts
    /// the countdown. False when a card is already up or the overlay cannot show one.
    @discardableResult
    public func openWriting(recipient: String?) -> Bool {
        guard !isOpen, !Task.isCancelled else { return false }
        generation += 1
        card = DraftCardState(recipient: recipient, text: "", sendAfter: nil, writing: true)
        if render() { return true }
        finish(.cancel)
        return false
    }

    /// The text written so far, shown while the card is writing.
    public func writingArrived(_ textSoFar: String) { send(.textArrived(textSoFar)) }

    /// Closes a card that is still writing (the writer failed or was stopped).
    public func closeWriting() {
        if card?.phase == .writing { finish(.cancel) }
    }

    // MARK: The machine

    private func send(_ event: DraftCardState.Event) {
        guard var c = card else { return }
        let wasEditing: Bool
        if case .editing = c.phase { wasEditing = true } else { wasEditing = false }
        let effect = c.handle(event)
        card = c
        apply(effect)
        // A rewrite is on screen: it is read like the first draft, and its countdown waits for the reading.
        if wasEditing, case .rewritten = event, let shown = card, !shown.isFinished, shownText == shown.text {
            onShowDraft?(shown.recipient, shown.text)
        }
    }

    private func apply(_ effect: DraftCardState.Effect) {
        switch effect {
        case .none:
            if !render() { finish(.cancel) }
        case .cancel:
            finish(.cancel)
        case .send(let text):
            // The structural rule: only the text on screen goes out.
            finish(text == shownText ? .send(finalText: text) : .cancel)
        case .rewrite(let text, let how):
            guard render() else { finish(.cancel); return }
            guard let rewriter = rewriter() else { send(.editFailed(ActionExecutor.rewriteNeedsModel)); return }
            let gen = generation
            edit = Task { [weak self] in
                let event: DraftCardState.Event
                do {
                    let answer = try await rewriter.rewriteDraft(text, how)
                    event = .rewritten(try RewriteResult.clean(answer, source: text))
                } catch let e as RewriteError {
                    event = .editFailed(e.message)
                } catch let e as IntentError {
                    event = .editFailed(PipelineText.hud(for: e) ?? Self.editFailedLine)
                } catch {
                    event = .editFailed(Self.editFailedLine)
                }
                guard !Task.isCancelled, let self, self.generation == gen else { return }
                self.send(event)
            }
        }
    }

    /// Puts the card on screen as it now is. False when the overlay could not.
    @discardableResult
    private func render() -> Bool {
        guard let card else { return false }
        let shown = overlay.showDraftCard(DraftCardContent(card))
        shownText = shown ? card.text : nil
        return shown
    }

    private func startTicker() {
        ticker?.cancel()
        let gen = generation, step = tick
        ticker = Task { [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: step)
                let now = ContinuousClock.now
                guard !Task.isCancelled, let self, self.generation == gen, self.card != nil else { return }
                // While NoHands reads the draft (or says anything) the countdown holds: it starts when the reading ends.
                if !self.speaking { self.send(.tick(last.duration(to: now))) }
                last = now
            }
        }
    }

    private func finish(_ answer: DraftAnswer) {
        ticker?.cancel(); ticker = nil
        edit?.cancel(); edit = nil
        card = nil
        shownText = nil
        generation += 1
        overlay.hideDraftCard()
        let wait = draftWait
        draftWait = nil
        wait?.resume(returning: answer)
    }

    private func answerConfirm(_ yes: Bool) {
        guard confirming else { return }
        confirmTimer?.cancel(); confirmTimer = nil
        confirming = false
        generation += 1
        overlay.hideDraftCard()
        let wait = confirmWait
        confirmWait = nil
        wait?.resume(returning: yes)
    }
}
