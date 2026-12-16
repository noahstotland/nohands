import Foundation

/// Speculative start (plan P1): on the local router path, the router's call starts at the first pause or at the
/// end-of-turn signal, on the words heard so far. When the utterance closes with the same words, the answer already in
/// flight (or already back) is used; when speech goes on, the call is cancelled and the merged words are routed as
/// usual. Only reads run before the end of speech is confirmed (`SpeculativeStep`).
public enum SpeculativeStart {
    /// The words to route now for `partial`, or nil. Only a partial decoded at a pause (the short pause, the early close
    /// or the end-of-turn pass), only words early start would prepare a task for (`EarlyStart.shouldPrepare`: command
    /// mode, at least four words, addressed, no grammar command, macro, dictation, edit or rewrite phrase), and never
    /// words that are or may be becoming a stop (`StopWords.mayBeStop`), that name a word the end-of-turn rule refuses
    /// (`EndpointPolicy.namesGuardedWord`), or that end on a word that may be the start of one ("del", "canc"). The
    /// words are returned without the attention word.
    public static func words(_ partial: PartialTranscript, mode: Mode, grammar: CommandGrammar,
                             attention: AttentionGate = .off, macros: Macros = Macros(), frontmost: String? = nil) -> String? {
        guard partial.atPause,
              EarlyStart.shouldPrepare(partial, mode: mode, grammar: grammar, attention: attention, macros: macros,
                                       frontmost: frontmost) else { return nil }
        let said = Steering.words(partial.text, attention: attention)
        guard !attention.isStop(partial.text, busy: true), !StopWords.mayBeStop(said) else { return nil }
        let policy = EndpointPolicy(grammar: grammar, attention: attention, macros: macros)
        if policy.namesGuardedWord(said, frontmost: frontmost) { return nil }
        if let last = CommandGrammar.normalize(said).last, last.count >= 3,
           EndpointPolicy.guardedWords.contains(where: { $0 != last && $0.hasPrefix(last) }) { return nil }
        return said
    }

    /// Whether `confirmed` is the same request as `flight`, the words a call was started on: as `PartialStabilizer`
    /// compares two partials, every word of `confirmed` agrees with `flight` and neither has a word more. Case and
    /// punctuation do not count; any other difference (a word changed, added or dropped) is another request.
    public static func sameWords(_ flight: String, _ confirmed: String) -> Bool {
        var stabilizer = PartialStabilizer()
        let first = stabilizer.update(flight)
        let next = stabilizer.update(confirmed)
        func count(_ s: String) -> Int { s.split(whereSeparator: { $0.isWhitespace }).count }
        return count(next.text) > 0 && count(next.stable) == count(next.text) && count(first.text) == count(next.text)
    }
}

/// The one speculative call of an utterance, decided from the stream of partials (plan P1). Pure: the pipeline and the
/// speech bench drive the same rule.
public struct SpeculationTracker: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        /// Start a call on these words (cancelling any other first).
        case start(String)
        /// Cancel the call in the air: the speaker went on, or the words are no longer allowed.
        case cancel
        /// Nothing changes.
        case keep
    }

    /// The words of the call in the air, nil when there is none.
    public private(set) var words: String?

    public init() {}

    /// A partial of the open utterance. `said`: its words without the attention word; `eligible`: what
    /// `SpeculativeStart.words` gave for it. The same words again keep the call; new allowed words at a pause start a
    /// new one; a partial between pauses that still has exactly the call's words keeps it (the same speech decoded
    /// again); anything else is speech that went on, or words now refused, and cancels it.
    public mutating func heard(_ partial: PartialTranscript, said: String, eligible: String?) -> Step {
        if let eligible {
            if let words, SpeculativeStart.sameWords(words, eligible) { return .keep }
            words = eligible
            return .start(eligible)
        }
        guard let words else { return .keep }
        if !partial.atPause, SpeculativeStart.sameWords(words, said) { return .keep }
        self.words = nil
        return .cancel
    }

    /// The utterance closed with `confirmed` (without the attention word): true when the call in the air is this same
    /// request and its answer may be used. Either way the tracker is clear afterwards; on false the caller cancels.
    public mutating func confirm(_ confirmed: String) -> Bool {
        defer { words = nil }
        guard let words else { return false }
        return SpeculativeStart.sameWords(words, confirmed)
    }

    /// No utterance is open any more (a stop, a pause of the pipeline, words that went elsewhere).
    public mutating func reset() { words = nil }

    /// For the speech bench: the stream `partials` (in order, each with when it arrived) and the words released at
    /// `releasedAt`. Returns when the call that the release would use was started, or nil when the release starts its
    /// own call (no call, or one on other words). Partials at or after the release are ignored.
    public static func replay(_ partials: [(partial: PartialTranscript, at: Double)], released: String, releasedAt: Double,
                              said: (PartialTranscript) -> String, eligible: (PartialTranscript) -> String?) -> Double? {
        var tracker = SpeculationTracker()
        var startedAt: Double?
        for (partial, at) in partials where at < releasedAt {
            switch tracker.heard(partial, said: said(partial), eligible: eligible(partial)) {
            case .start: startedAt = at
            case .cancel: startedAt = nil
            case .keep: break
            }
        }
        return tracker.confirm(released) ? startedAt : nil
    }
}

/// What may run before the end of speech is confirmed (plan P1). Keyed on what a step is, never on the words, and on
/// the step's first stage only: what follows it waits for the confirmed end unless it is a read too.
public enum SpeculativeStep {
    public enum Verdict: Equatable, Sendable {
        /// A read: it may run at once, its result held until the end of speech is confirmed. Cancelled, it leaves
        /// nothing behind: no row, card, panel, log entry or memory write.
        case runsNow
        /// It types, clicks, opens, sends, creates, changes something or shows something that can count down or send:
        /// it waits for the confirmed end of speech.
        case waits
    }

    /// A skill is a read when it produces data for an answer or a later step (`SkillDefinition.produces`) and its class
    /// is `none` or `reads_private`. The class alone is not enough either way: `app.open`, `browser.open`,
    /// `calendar.create` and `notes.create` are class `none` and change things; `mail.draft_reply` is `reads_private`
    /// and makes a draft. A skill that produces nothing does something, so it waits, as an unknown skill does.
    public static func verdict(skill name: String, catalog: [SkillDefinition] = SkillCatalog.all) -> Verdict {
        guard let skill = catalog.first(where: { $0.name == name }), skill.produces != nil,
              skill.consequence == .none || skill.consequence == .readsPrivate else { return .waits }
        return .runsNow
    }

    /// The first stage of a router step. The chain plan call is one more model call, a read. A send by name starts with
    /// the contact lookup, and a composed text with the writer's call: reads, as long as the text is held and no card is
    /// shown (the card can count down). A skill or a chain is judged by its (first) skill. A grammar command, a line on
    /// the row and an ignored request wait: they act, or show or log what happened.
    public static func verdict(_ step: RouterStep, catalog: [SkillDefinition] = SkillCatalog.all) -> Verdict {
        switch step {
        case .planChain, .write: return .runsNow
        case .runSkill(let call): return Writer.needsRecipient(call) ? .runsNow : verdict(skill: call.name, catalog: catalog)
        case .runChain(let chain): return chain.steps.first.map { verdict(skill: $0.skill, catalog: catalog) } ?? .waits
        case .runCommand, .tell, .nothing, .notSupported: return .waits
        }
    }
}
