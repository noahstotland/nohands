import Foundation

/// Whether the words still being spoken are clearly a task request, so the harmless part of a task (reading the
/// screen, the picture, warming the model) may start before the utterance ends (NH-227).
public enum EarlyStart {
    /// Commands are short, and the free-text ones (`type …`, `search for …`) parse from their lead on: four words the
    /// grammar does not take are not the start of a command in practice.
    public static let minWords = 4

    /// True only in command mode, for stable words (all of them at a pause) that address NoHands (or the attention
    /// word is off), are no stop, dictation command, text edit, rewrite or spelling, count at least `minWords`, and that
    /// neither the grammar (exact or a near miss, with or without a focused field) nor a macro takes.
    public static func shouldPrepare(_ partial: PartialTranscript, mode: Mode, grammar: CommandGrammar,
                                     attention: AttentionGate = .off, macros: Macros = Macros(),
                                     frontmost: String? = nil) -> Bool {
        guard mode == .command else { return false }
        let heard = partial.atPause ? partial.text : partial.stable
        let words: String
        switch attention.check(heard) {
        case .off: words = heard
        case .addressed(let rest): words = rest
        case .wordOnly, .notAddressed: return false
        }
        let tokens = CommandGrammar.normalize(words)
        guard tokens.count >= minWords, tokens.first != "spell" else { return false }
        if attention.isStop(words, busy: true) || ModeMachine.isDictationCommand(words)
            || ModeMachine.namesTextEdit(words) || ModeMachine.namesRewrite(words) {
            return false
        }
        if grammar.match(words, frontmost: frontmost) != nil
            || grammar.match(words, frontmost: frontmost, textFocused: true) != nil { return false }
        return macros.match(words) == nil
    }
}
