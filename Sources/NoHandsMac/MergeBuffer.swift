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
    private let emit: @Sendable (String, LatencyTrace) -> Void
    private let onHold: @Sendable (String) -> Void
    private var pending: Pending?
    private var speechActive = false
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
         onHold: @escaping @Sendable (String) -> Void,
         emit: @escaping @Sendable (String, LatencyTrace) -> Void) {
        self.merger = merger
        self.gate = gate
        self.isComplete = isComplete
        self.wait = wait
        self.heldForSafety = heldForSafety
        self.onHold = onHold
        self.emit = emit
    }

    func set(mode: Mode) { self.mode = mode }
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
    /// pending, words the policy lets close at the middle wait or sooner. Anything else returns false and the full
    /// pass decides.
    func earlyTranscript(_ text: String, trace: LatencyTrace) -> Bool {
        accept(text, trace: trace, upTo: .middle)
    }

    /// Text decoded at the short pause. Accepted only for a stop phrase or words the policy lets close at the short
    /// wait (command mode, nothing pending); released at once, with no merge hold.
    func pauseTranscript(_ text: String, trace: LatencyTrace) -> Bool {
        guard mode == .command else { return false }
        return accept(text, trace: trace, upTo: .short)
    }

    private func accept(_ text: String, trace: LatencyTrace, upTo limit: EndpointWait) -> Bool {
        guard mode != .sleep else { return false }
        if !(mode == .command && gate.isStop(text, busy: busy)) {
            guard pending == nil, wait(text, mode) <= limit else { return false }
        }
        transcript(text, trace: trace)
        return true
    }

    /// True when the early pass's `text` waits only for safety (see `EndpointPolicy.isHeldForSafety`).
    func isHeldForSafety(_ text: String) -> Bool { heldForSafety(text, mode) }
    /// Words are waiting for more speech to join them.
    var isHolding: Bool { pending != nil }

    /// Words heard so far of speech still going on: shown on the listening row after anything pending. Stray speech
    /// with the attention word on is shown nowhere, as in `transcript`.
    func partial(_ text: String) {
        guard mode != .sleep, !text.isEmpty else { return }
        let display = pending.map { UtteranceMerger.merge($0.transcript, text) } ?? text
        if gated && gate.check(display) == .notAddressed { return }
        partialShown = true
        onHold(display)
    }

    func transcript(_ text: String, trace: LatencyTrace) {
        speechActive = false
        partialShown = false   // the words take over the row: released, or held and shown below
        // A stop phrase or a dictation command is never merged: it must reach the pipeline on its own, at once.
        if gate.isStop(text, busy: busy) {
            // In command mode a stop also cancels what was still being said; in dictation the words already
            // spoken are kept (typed) before the stop.
            if mode == .dictation { flush() } else { discardPending() }
            pending = Pending(transcript: text, trace: trace)
            flush()
            return
        }
        if mode == .dictation && ModeMachine.isDictationCommand(text, attention: gate) {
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
        let hold = holdDuration(for: next.transcript)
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
        discardPending()
        partialShown = false
    }

    /// Command mode with the attention word on.
    private var gated: Bool { gate.isOn && mode == .command }

    private func holdDuration(for transcript: String) -> Duration {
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
        return merger.hold(for: phrase, isComplete: isComplete(transcript, mode))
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
