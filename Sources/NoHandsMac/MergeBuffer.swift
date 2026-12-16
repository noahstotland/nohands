import Foundation
import NoHandsCore

/// Sits between ASR and execution. A finished transcript is held for a short window; if the VAD reports
/// speech again inside it, the next transcript is appended and the window restarts, so a mid-command pause
/// yields one merged request. Grammar commands that are not left hanging are released immediately; a stop phrase
/// (and, in dictation, "stop dictating" / "command mode") is never merged and always released immediately.
actor MergeBuffer {
    struct Pending: Sendable {
        var transcript: String
        var trace: LatencyTrace
    }

    private let merger: UtteranceMerger
    private let gate: AttentionGate
    private let isComplete: @Sendable (String, Mode) -> Bool
    /// How long `EndpointPolicy` says to wait after the words. The default answers `long`, so a buffer built without
    /// the grammar never closes early.
    private let wait: @Sendable (String, Mode) -> EndpointWait
    /// `EndpointPolicy.isHeldForSafety`: a complete command that waits long only because it is destructive or asks first.
    private let heldForSafety: @Sendable (String, Mode) -> Bool
    /// `EndpointPolicy.takesOptionalContinuation`: a whole command only an optional number or argument could follow
    /// ("volume up", "right click"). Closed early, it is held for the merger's `completeWindowMs` so a continuation joins it.
    private let optional: @Sendable (String, Mode) -> Bool
    /// `EndpointPolicy.closesOnEndOfTurn`: words the end-of-utterance model may close sooner than the wait says.
    private let endOfTurn: @Sendable (String, Mode) -> Bool
    private let emit: @Sendable (String, LatencyTrace) -> Void
    private let onHold: @Sendable (String) -> Void
    private var pending: Pending?
    private var speechActive = false
    /// The audio stage hears voice in the open VAD segment now (its pause tracker; false when that is not usable).
    private var voiceOn = false
    private var mode: Mode = .command
    /// A task runs or NoHands speaks: a near miss of a stop phrase counts as a stop (NH-214, NH-227).
    private var busy = false
    private var timer: Task<Void, Never>?
    private var generation = 0
    /// A partial transcript is on the listening row: cleared if the speech is abandoned.
    private var partialShown = false
    /// If speech started but no transcript or abandon notice ever arrives, flush anyway.
    static let safetyTimeout: Duration = .seconds(20)

    init(merger: UtteranceMerger,
         gate: AttentionGate = .off,
         isComplete: @escaping @Sendable (String, Mode) -> Bool,
         wait: @escaping @Sendable (String, Mode) -> EndpointWait = { _, _ in .long },
         heldForSafety: @escaping @Sendable (String, Mode) -> Bool = { _, _ in false },
         optional: @escaping @Sendable (String, Mode) -> Bool = { _, _ in false },
         endOfTurn: @escaping @Sendable (String, Mode) -> Bool = { _, _ in false },
         onHold: @escaping @Sendable (String) -> Void,
         emit: @escaping @Sendable (String, LatencyTrace) -> Void) {
        self.merger = merger
        self.gate = gate
        self.isComplete = isComplete
        self.wait = wait
        self.heldForSafety = heldForSafety
        self.optional = optional
        self.endOfTurn = endOfTurn
        self.onHold = onHold
        self.emit = emit
    }

    func set(mode: Mode) { self.mode = mode }
    /// Command mode: a request may name a person (plan P2); dictated words are never changed.
    var inCommandMode: Bool { mode == .command }
    func set(busy: Bool) { self.busy = busy }

    /// The early ASR pass (the VAD's early silence): command mode, and dictation for its own commands. In sleep nothing
    /// closes before the full silence.
    var wantsEarlyPass: Bool { mode != .sleep }
    /// The short-pause pass: command mode only (dictation commands never close on the short pause).
    var wantsPausePass: Bool { mode == .command }
    /// Partial transcripts while the user speaks: not in sleep, where nothing is shown or acted on.
    var wantsPartials: Bool { mode != .sleep }

    /// Text from the early pass, heard after the VAD's early silence while the utterance is still open. Accepted
    /// (released through `transcript`) when it can be acted on now: a stop phrase in command mode, or, with nothing
    /// pending, words the policy lets close at the middle wait or sooner. `endOfTurn`: the end-of-utterance model heard
    /// the speaker finish, so words its rule allows are accepted whatever the wait, unless a task runs (NH-228). Anything
    /// else returns false and the full pass decides.
    func earlyTranscript(_ text: String, trace: LatencyTrace, endOfTurn: Bool = false) -> Bool {
        accept(text, trace: trace, upTo: .middle, endOfTurn: endOfTurn)
    }

    /// Text decoded at the short pause. Accepted only for a stop phrase, words the policy lets close at the short wait,
    /// or, with `endOfTurn`, words the end-of-utterance rule allows (command mode, nothing pending, no task); released at once
    /// unless they take an optional continuation.
    func pauseTranscript(_ text: String, trace: LatencyTrace, endOfTurn: Bool = false) -> Bool {
        guard mode == .command else { return false }
        return accept(text, trace: trace, upTo: .short, endOfTurn: endOfTurn)
    }

    private func accept(_ text: String, trace: LatencyTrace, upTo limit: EndpointWait, endOfTurn ended: Bool) -> Bool {
        guard mode != .sleep else { return false }
        var heldOpen = false
        if !(mode == .command && gate.isStop(text, busy: busy)) {
            let wait = wait(text, mode)
            // Never while a task runs: it may be waiting for these words as its answer or its yes.
            guard pending == nil, wait <= limit || (ended && !busy && endOfTurn(text, mode)) else { return false }
            // Closed on the model alone, a command that would have waited the full silence keeps a hold, so speech
            // that goes on can still join it ("type hello … world"); a request for the model has its merge window.
            heldOpen = wait == .long && isComplete(text, mode)
        }
        transcript(text, trace: trace, early: true, heldOpen: heldOpen)
        // The speaker already went on while this pass was decoded: anything it left pending waits for the words.
        if voiceOn { speakerWentOn() }
        return true
    }

    /// True when the early pass's `text` waits only for safety (see `EndpointPolicy.isHeldForSafety`).
    func isHeldForSafety(_ text: String) -> Bool { heldForSafety(text, mode) }
    /// Words are waiting for more speech to join them.
    var isHolding: Bool { pending != nil }

    /// The audio stage's pause tracker hears voice (true) or quiet (false) in the open VAD segment.
    func voiceHeard(_ on: Bool) {
        voiceOn = on
        if on { speakerWentOn() }
    }

    /// Voice again inside the open VAD segment, which reports no new start (the pause tracker, or a partial's words):
    /// anything pending waits for the words, as after `speechStarted` (NH-228: "volume up … five" runs once). The full
    /// pass, or speech that comes to nothing, settles the wait.
    private func speakerWentOn() {
        guard mode != .sleep, pending != nil, !speechActive else { return }
        speechActive = true
        schedule(after: Self.safetyTimeout)
    }

    /// Words heard so far of speech still going on: shown on the listening row after anything pending. Stray speech
    /// with the attention word on is shown nowhere, as in `transcript`.
    func partial(_ text: String) {
        guard mode != .sleep, !text.isEmpty else { return }
        speakerWentOn()
        let display = pending.map { UtteranceMerger.merge($0.transcript, text) } ?? text
        if gated && gate.check(display) == .notAddressed { return }
        partialShown = true
        onHold(display)
    }

    /// `early`: closed at a pause or the early close rather than the full silence (the hold of an optional
    /// continuation then covers the silence the speaker no longer gets).
    /// `heldOpen`: closed on the end-of-utterance model alone; held at least `completeWindowMs`.
    func transcript(_ text: String, trace: LatencyTrace, early: Bool = false, heldOpen: Bool = false) {
        speechActive = false
        partialShown = false   // the words take over the row: released, or held and shown below
        // A stop phrase, a dictation command or "can you hear me" is never merged: it must reach the pipeline on its
        // own, at once.
        if gate.isStop(text, busy: busy) {
            // In command mode a stop also cancels what was still being said; in dictation the words already
            // spoken are kept (typed) before the stop.
            if mode == .dictation { flush() } else { discardPending() }
            pending = Pending(transcript: text, trace: trace)
            flush()
            return
        }
        if (mode == .dictation && ModeMachine.isDictationCommand(text, attention: gate))
            || (mode == .command && Steering.isPresenceCheck(text, attention: gate)) {
            flush()
            pending = Pending(transcript: text, trace: trace)
            flush()
            return
        }
        // With the attention word on, stray speech is never merged into a command that addresses it.
        if gated, pending != nil {
            switch gate.check(text) {
            case .addressed, .wordOnly: flush()
            case .notAddressed, .off: break
            }
        }
        var next = Pending(transcript: text, trace: trace)
        if let p = pending { next.transcript = UtteranceMerger.merge(p.transcript, text) }
        pending = next
        var hold = holdDuration(for: next.transcript, early: early)
        if heldOpen { hold = max(hold, .milliseconds(merger.completeWindowMs)) }
        if hold == .zero { flush(); return }
        // Stray speech is held (it may still be the start of "computer …") but shown nowhere.
        if !(gated && gate.check(next.transcript) == .notAddressed) { onHold(next.transcript) }
        schedule(after: hold)
    }

    /// The VAD saw speech begin: whatever is pending waits for that speech's transcript.
    func speechStarted() {
        guard pending != nil else { return }
        speechActive = true
        schedule(after: Self.safetyTimeout)
    }

    /// Speech ended without a usable transcript (too short, silent, ASR error): resume the normal window.
    func speechAbandoned() {
        if pending == nil, partialShown {   // a partial opened a row for speech that came to nothing
            partialShown = false
            onHold("")
        }
        guard speechActive, let p = pending else { return }
        speechActive = false
        let hold = holdDuration(for: p.transcript)
        if hold == .zero { flush() } else { schedule(after: hold) }
    }

    func reset() {
        voiceOn = false
        discardPending()
        partialShown = false
    }

    /// Command mode with the attention word on.
    private var gated: Bool { gate.isOn && mode == .command }

    private func holdDuration(for transcript: String, early: Bool = false) -> Duration {
        // The word alone waits like a dangling word, so "computer … go back" said in two breaths is one command.
        // The merger's rules (dangling last word, a leading "spell") apply to what follows the word.
        var phrase = transcript
        if gated {
            switch gate.check(transcript) {
            case .wordOnly: return .milliseconds(merger.unfinishedWindowMs)
            case .addressed(let rest): phrase = rest
            case .notAddressed, .off: break
            }
        }
        let hold = merger.hold(for: phrase, isComplete: isComplete(transcript, mode))
        // An optional continuation closed early waits the complete window for its number or argument; at the full
        // silence it never waits longer than that ("zoom in" is whole, though it ends on "in").
        guard optional(transcript, mode) else { return hold }
        let window = Duration.milliseconds(merger.completeWindowMs)
        return early ? window : min(hold, window)
    }

    private func discardPending() {
        generation += 1
        timer?.cancel()
        timer = nil
        pending = nil
        speechActive = false
    }

    private func schedule(after delay: Duration) {
        generation += 1
        let gen = generation
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.fire(gen)
        }
    }

    private func fire(_ gen: Int) {
        guard gen == generation else { return }
        flush()
    }

    private func flush() {
        generation += 1
        timer?.cancel()
        timer = nil
        speechActive = false
        guard let p = pending else { return }
        pending = nil
        emit(p.transcript, p.trace)
    }
}
