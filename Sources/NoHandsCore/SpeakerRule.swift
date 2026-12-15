import Foundation

/// What a finished utterance's speaker check decided (NH-220).
public enum SpeakerVerdict: Equatable, Sendable {
    /// The enrolled voice, or a check that could not run: handled as usual.
    case accept
    /// A stop phrase: handled as usual from any voice, never scored.
    case stop
    /// Not acted on.
    case drop(DropReason)

    public enum DropReason: Equatable, Sendable {
        /// The voice did not match the enrolled one closely enough.
        case otherVoice
        /// NoHands' own voice, heard while it spoke or just after.
        case ownVoice
    }
}

/// How sure the speaker check must be before a phrase acts.
public enum SpeakerCommandClass: Equatable, Sendable {
    /// A stop phrase: always accepted.
    case stop
    /// A phrase the near-miss pass refuses (close, quit, delete, send, lock, asks first, or a destructive dictation
    /// edit): needs a confident match whatever its length.
    case guarded
    /// Anything else, dictated words and requests for the model included.
    case ordinary
}

/// The cosine scores that accept a voice. Short speech (under `shortSeconds`) scores lower for the same voice, so it gets
/// the lower `short` bar; a guarded command always needs `confident`. `ownVoice` is the score against NoHands' own voice
/// above which an utterance heard while it speaks is its own voice.
public struct SpeakerThresholds: Equatable, Sendable {
    public var accept: Float
    public var short: Float
    public var confident: Float
    public var ownVoice: Float
    public var shortSeconds: Double

    public static let standard = SpeakerThresholds(accept: 0.55, short: 0.5, confident: 0.58)

    public init(accept: Float, short: Float, confident: Float, ownVoice: Float = 0.5, shortSeconds: Double = 1.0) {
        self.accept = accept
        self.short = short
        self.confident = confident
        self.ownVoice = ownVoice
        self.shortSeconds = shortSeconds
    }
}

/// The accept rule. Pure: the pipeline gives it the scores, the speech length and the command's class.
public enum SpeakerRule {
    /// How long after NoHands stops speaking an utterance may still be its own voice (as `SelfEcho`).
    public static let ownVoiceTail: Duration = .seconds(1)

    /// - `score`: the utterance against the enrolled voice; nil when it could not be scored (accepted: a failed check
    ///   never rejects the user).
    /// - `ownVoiceScore`: against NoHands' own voice; nil unless NoHands was speaking (see `isSpeaking`).
    /// - `seconds`: how much of the utterance is speech.
    public static func verdict(score: Float?, ownVoiceScore: Float?, seconds: Double, kind: SpeakerCommandClass,
                               thresholds: SpeakerThresholds = .standard) -> SpeakerVerdict {
        if kind == .stop { return .stop }
        if let own = ownVoiceScore, own >= thresholds.ownVoice, own > (score ?? -1) { return .drop(.ownVoice) }
        guard let score else { return .accept }
        let bar: Float
        switch kind {
        case .guarded: bar = thresholds.confident
        case .ordinary, .stop: bar = seconds < thresholds.shortSeconds ? thresholds.short : thresholds.accept
        }
        return score >= bar ? .accept : .drop(.otherVoice)
    }

    /// True when an utterance that ended at `utteranceEnd` overlaps `spoken`: after it started, and no later than
    /// `tail` after it ended (no limit while it still plays).
    public static func isSpeaking(at utteranceEnd: ContinuousClock.Instant, spoken: SpokenLine?,
                                  tail: Duration = ownVoiceTail) -> Bool {
        guard let spoken, utteranceEnd >= spoken.start else { return false }
        guard let end = spoken.end else { return true }
        return utteranceEnd <= end + tail
    }

    /// The class of `transcript` in `mode`. In command mode a grammar hit (with or without a focused field) is guarded
    /// when it is one of the kinds the near-miss pass refuses for their consequences: it asks first, names a hard word
    /// (close, quit, delete, send, lock, …) or an irreversible verb outside typed text, closes or deletes, presses Return
    /// or a shortcut the shortcut guard refuses, locks the screen or empties the trash. In dictation, "scratch that",
    /// "delete word", "delete that" and edits that delete or replace words are. A macro is guarded when any of its steps is.
    public static func commandClass(_ transcript: String, mode: Mode, grammar: CommandGrammar,
                                    attention: AttentionGate = .off, macros: Macros = Macros(),
                                    frontmost: String? = nil) -> SpeakerCommandClass {
        if attention.isStop(transcript) { return .stop }
        var phrase = transcript
        if case .addressed(let rest) = attention.check(transcript) { phrase = rest }
        switch mode {
        case .sleep:
            return .ordinary
        case .dictation:
            let words = CommandGrammar.normalize(phrase).joined(separator: " ")
            if ["scratch that", "delete word", "delete that"].contains(words) { return .guarded }
            switch CommandGrammar.parseEdit(phrase, textFocused: true) {
            case .delete, .deletePhrase, .replace: return .guarded
            default: return .ordinary
            }
        case .command:
            if let macro = macros.match(phrase) {
                let steps = macro.steps.map { commandClass($0, mode: .command, grammar: grammar, frontmost: frontmost) }
                return steps.contains(.guarded) ? .guarded : .ordinary
            }
            let words = CommandGrammar.normalize(phrase)
            for focused in [false, true] {
                guard let hit = grammar.match(phrase, frontmost: frontmost, textFocused: focused) else { continue }
                let names = !hit.actions.carriesSpokenText
                    && (!CommandGrammar.hardWords.isDisjoint(with: words) || IrreversibleGuard.namesVerb(words))
                if hit.confirm != nil || names || hit.actions.contains(where: isGuarded)
                    || ShortcutGuard.blocked(hit.actions, goal: "") != nil { return .guarded }
            }
            return .ordinary
        }
    }

    /// Closes, deletes or locks (`EndpointPolicy.isDestructive`), sends (Return, or Control-M or Control-J), or empties
    /// the trash.
    static func isGuarded(_ action: Action) -> Bool {
        if EndpointPolicy.isDestructive(action) { return true }
        switch action {
        case .pressKey(let chord):
            return chord.key == .return || ([.m, .j].contains(chord.key) && chord.modifiers.contains(.control))
        case .system(let command):
            return command == .emptyTrash
        default:
            return false
        }
    }
}
