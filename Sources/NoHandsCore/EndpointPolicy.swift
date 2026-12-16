import Foundation

/// How long to wait after speech stops before acting on what was heard.
/// `short`: the short pause (`shortPauseMs`); `middle`: today's early close (`earlySilenceMs`); `long`: the VAD's full
/// silence (`silenceMs`) and then the merge window.
public enum EndpointWait: Int, Comparable, Sendable {
    case short, middle, long
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Decides the wait from the words heard so far, the mode and the grammar. Pure: the pipeline asks it at each pause.
public struct EndpointPolicy: Sendable {
    private let grammar: CommandGrammar
    private let attention: AttentionGate
    private let macros: Macros
    /// False when nothing hears speech resume inside an open utterance (partial transcripts off): a command an optional
    /// argument could follow then waits as before NH-228, since its hold could not tell the argument was coming.
    public var optionalContinuations = true

    public init(grammar: CommandGrammar, attention: AttentionGate = .off, macros: Macros = Macros()) {
        self.grammar = grammar
        self.attention = attention
        self.macros = macros
    }

    /// The wait for `transcript` in `mode`. `textFocused` is asked only when it changes what the grammar makes of the
    /// words (an edit that names words in the field). `known`: the names at hand; a command that names one whole known
    /// name closes at the middle wait (NH-218).
    public func wait(for transcript: String, mode: Mode, frontmost: String? = nil,
                     textFocused: () -> Bool = { false }, known: KnownTargets = .none) -> EndpointWait {
        judge(transcript, mode: mode, frontmost: frontmost, textFocused: textFocused, known: known).wait
    }

    /// True for a complete command that waits `long` only because it is destructive or asks first (it would close early
    /// otherwise). When nothing is said after the early pass heard it, the pipeline acts on those words at the full
    /// silence instead of decoding the clip again: waiting longer must not change what the command does.
    public func isHeldForSafety(_ transcript: String, mode: Mode, frontmost: String? = nil,
                                textFocused: () -> Bool = { false }) -> Bool {
        judge(transcript, mode: mode, frontmost: frontmost, textFocused: textFocused).heldForSafety
    }

    private func judge(_ transcript: String, mode: Mode, frontmost: String?, textFocused: () -> Bool,
                       known: KnownTargets = .none) -> (wait: EndpointWait, heldForSafety: Bool) {
        let wait = classify(transcript, mode: mode, frontmost: frontmost, textFocused: textFocused, known: known)
        return (wait == .held ? .long : wait.endpoint, wait == .held)
    }

    private enum Verdict { case short, middle, long, held
        var endpoint: EndpointWait { self == .short ? .short : self == .middle ? .middle : .long }
    }

    private func classify(_ transcript: String, mode: Mode, frontmost: String?, textFocused: () -> Bool,
                          known: KnownTargets) -> Verdict {
        switch mode {
        case .sleep: return .long
        // Only the dictation commands may close early, and never on the short pause: a pause in a sentence that
        // starts "command mode" must not switch modes and send the rest of the sentence to the model. Deleting
        // ("scratch that", "delete word"), selecting (the words after it would be typed over the selection) and edits
        // that name words ("replace coffee with tea … and milk") wait the full silence; caret moves and case changes
        // close at the middle wait.
        case .dictation:
            guard ModeMachine.isDictationCommand(transcript, attention: attention) else { return .long }
            if ModeMachine.isDictationEscape(transcript, attention: attention) { return .middle }
            let words = if case .addressed(let rest) = attention.check(transcript) { rest } else { transcript }
            guard let edit = CommandGrammar.parseEdit(words, textFocused: true) else { return .long }
            switch edit {
            case .caret, .changeCase: return .middle
            default: return .long
            }
        case .command: break
        }
        if attention.isStop(transcript) { return .short }
        guard let phrase = addressed(transcript) else { return .long }
        let hit = match(phrase, frontmost: frontmost, textFocused: textFocused)
        if UtteranceMerger.isUnfinished(phrase) {
            // A whole command that only an optional number or argument could follow ("right click", "zoom in") closes
            // at the middle wait; the merge buffer then holds it so a continuation said in time joins it (NH-228).
            guard let hit, takesOptionalContinuation(phrase, hit: hit, frontmost: frontmost) else { return .long }
            return .middle
        }
        guard let hit else { return macros.match(phrase) != nil ? .middle : .long }
        let actions = hit.actions
        let nearMiss = Self.isNear(hit)
        let destructive = actions.contains { isDestructive($0, frontmost: frontmost) }
        // A name that is one whole known name is finished: nothing longer can follow it (NH-218); so is a known site
        // name (NH-228). Never for a near miss, a phrase that asks first or a destructive one.
        if hit.confirm == nil, !destructive, !nearMiss,
           known.closes(actions) || KnownTargets.closesSite(phrase, actions: actions) { return .middle }
        if hit.confirm == nil, !destructive, takesOptionalContinuation(phrase, hit: hit, frontmost: frontmost) {
            return .middle
        }
        if Self.spoken(actions, fromPack: hit.bundleID != nil) || CommandGrammar.opensRewrite(phrase) { return .long }
        if hit.confirm != nil || destructive { return .held }
        // A near miss ("hide grit") never closes on the short pause: more audio may still correct the word.
        if nearMiss { return .middle }
        if actions.allSatisfy(Self.isEasyToUndo), !extends(phrase, frontmost: frontmost) { return .short }
        return .middle
    }

    /// The words after the attention word, or the whole transcript with the word off; nil for stray speech or the word
    /// alone.
    private func addressed(_ transcript: String) -> String? {
        switch attention.check(transcript) {
        case .off: return transcript
        case .addressed(let rest): return rest
        case .wordOnly, .notAddressed: return nil
        }
    }

    private func match(_ phrase: String, frontmost: String?, textFocused: () -> Bool) -> GrammarMatch? {
        let plain = grammar.match(phrase, frontmost: frontmost)
        let ifFocused = grammar.match(phrase, frontmost: frontmost, textFocused: true)
        return plain == ifFocused || !textFocused() ? plain : ifFocused
    }

    private static func isNear(_ hit: GrammarMatch) -> Bool {
        if case .approximate = hit.kind { return true }
        return false
    }

    /// Words the speaker may still be saying. A pack's menu step presses a fixed title, so it carries none (NH-228); a
    /// typing lead ("jump to general") is not a pack hit and still carries its name.
    private static func spoken(_ actions: [Action], fromPack: Bool) -> Bool {
        actions.contains { action in
            if fromPack, case .menuItem = action { return false }
            return action.carriesSpokenText
        }
    }

    /// True for a whole command whose only continuation is an optional number or argument, and which is neither
    /// destructive nor asks first: it ends on a command word and names nothing ("click", "right click", "hide"), it is a
    /// whole table phrase that ends on a function word ("zoom in"), or its only payload is a volume step or level, play,
    /// or a skip. Never a near miss, a "spell" or "rewrite" phrase. The merge buffer holds such a command for
    /// `mergeWindowCompleteMs` after an early close, so "volume up … five" runs once, as "volume up five" (NH-228).
    public func takesOptionalContinuation(_ transcript: String, mode: Mode, frontmost: String? = nil,
                                          textFocused: () -> Bool = { false }) -> Bool {
        guard mode == .command, !attention.isStop(transcript), let phrase = addressed(transcript),
              let hit = match(phrase, frontmost: frontmost, textFocused: textFocused) else { return false }
        return takesOptionalContinuation(phrase, hit: hit, frontmost: frontmost)
    }

    private func takesOptionalContinuation(_ phrase: String, hit: GrammarMatch, frontmost: String?) -> Bool {
        let words = CommandGrammar.normalize(phrase)
        guard optionalContinuations, let last = words.last, hit.confirm == nil, !Self.isNear(hit), words.first != "spell",
              !CommandGrammar.opensRewrite(phrase), !hit.actions.isEmpty,
              !hit.actions.contains(where: { isDestructive($0, frontmost: frontmost) }) else { return false }
        let actions = hit.actions
        if UtteranceMerger.commandWords.contains(last) { return !Self.spoken(actions, fromPack: hit.bundleID != nil) }
        if UtteranceMerger.functionWords.contains(last) {
            let key = words.joined(separator: " ")
            let pack = frontmost.flatMap(grammar.packs.phrases(for:))
            return (CommandGrammar.exact[key] != nil || pack?[key] != nil) && !Self.spoken(actions, fromPack: hit.bundleID != nil)
        }
        guard actions.count == 1 else { return false }
        switch actions[0] {
        case .volume(let change):
            if case .mute = change { return false }
            return true
        case .media(.play), .media(.skip): return true
        default: return false
        }
    }

    /// Every word that lets a task step past a guard: a guarded verb's forms ("sent", "order", "deleted") and the close
    /// and quit words ("exit", "shut").
    private static let allowingWords = IrreversibleGuard.goalForms.union(ShortcutGuard.allowWords.values.flatMap { $0 })

    /// True when the end-of-utterance model may close `transcript` at the short pause or the early close although the
    /// wait is longer (NH-228): command mode only; never a stop (already short), stray speech with the attention word
    /// on, a phrase ending on a function word or starting with "spell", a near miss, a destructive or asking-first
    /// command, anything the speaker check guards (a Return, a send chord, emptying the Trash), or words that name a
    /// guarded verb or a hard word, parsed or not ("click send", "send bob a message …", "quit slack"), also in a
    /// macro's steps, or a spoken yes ("yes", "do it"): what they lead to cannot be taken back. Every other grammar
    /// command, a macro name, and a phrase the grammar does not parse (a task request) may close. The merge buffer also
    /// refuses it while a task runs, which may be waiting for these words.
    public func closesOnEndOfTurn(_ transcript: String, mode: Mode, frontmost: String? = nil,
                                  textFocused: () -> Bool = { false }) -> Bool {
        guard mode == .command, !attention.isStop(transcript), let phrase = addressed(transcript) else { return false }
        let words = CommandGrammar.normalize(phrase)
        guard let last = words.last, words.first != "spell", !UtteranceMerger.functionWords.contains(last) else { return false }
        if namesGuardedWord(phrase, frontmost: frontmost) { return false }
        guard let hit = match(phrase, frontmost: frontmost, textFocused: textFocused) else { return true }
        return hit.confirm == nil && !Self.isNear(hit)
            && !hit.actions.contains { isDestructive($0, frontmost: frontmost) }
    }

    /// Every word the end-of-utterance rule refuses on sight: the hard words and the forms that let a step past a guard.
    static let guardedWords = CommandGrammar.hardWords.union(allowingWords)

    /// The part of `closesOnEndOfTurn` that reads only the words (also used by speculative start, plan P1): `phrase`
    /// (without the attention word) names a guarded verb or a hard word, parsed or not, also in a macro's steps; is
    /// something the speaker check guards; or is a spoken yes, which may be the answer that lets a held send go ahead.
    public func namesGuardedWord(_ phrase: String, frontmost: String? = nil) -> Bool {
        func guarded(_ phrase: String) -> Bool {
            let words = CommandGrammar.normalize(phrase)
            // Split as the guards split a goal ("Send…", "check out"), every form, negated or not: stricter than they are.
            let tokens = CommandGrammar.normalize(String(phrase.map { $0.isLetter || $0.isNumber ? $0 : " " }))
            let joined = zip(tokens, tokens.dropFirst()).map { $0 + $1 }
            return !CommandGrammar.hardWords.isDisjoint(with: words) || IrreversibleGuard.namesVerb(words)
                || !Self.allowingWords.isDisjoint(with: tokens + joined)
                || SpeakerRule.commandClass(phrase, mode: .command, grammar: grammar, macros: macros, frontmost: frontmost) == .guarded
        }
        if guarded(phrase) || macros.match(phrase).map({ $0.steps.contains(where: guarded) }) == true { return true }
        // A spoken yes may be the answer that lets a held send, payment or order go ahead: it keeps the full wait.
        return ConfirmAnswer.isYes(phrase)
    }

    /// `isDestructive(_:)`, plus what NH-210's guard and the irreversible guard say about the front app: a chord the
    /// shortcut guard holds there (sends, deletes, empties the Trash; built-in and pack rows), a plain Return where it
    /// sends a message, and a menu item whose title closes or quits, names a guarded verb or the word "trash", or is a
    /// guarded chord's menu form ("Move to Trash"). An unknown front app gets every chord row.
    public func isDestructive(_ action: Action, frontmost: String?) -> Bool {
        if Self.isDestructive(action) { return true }
        switch action {
        case .pressKey(let chord):
            if chord.key == .return, chord.modifiers.isEmpty, let frontmost { return ShortcutGuard.returnSendsApps.contains(frontmost) }
        case .menuItem(let title, _):
            let leaf = MenuMatch.leaf(of: title) ?? title
            if ShortcutGuard.blocked([action], goal: "") != nil
                || IrreversibleGuard.namesVerb(leaf.split(separator: " ").map(String.init)) { return true }
        default: break
        }
        return ShortcutGuard.heldVerb(action, goalWords: [], app: frontmost, packs: grammar.packs) != nil
    }

    /// Scrolling, moving the pointer by a step or to a number, showing or hiding numbers and the grid, switching mode:
    /// a wrong one is undone by saying the opposite.
    public static func isEasyToUndo(_ action: Action) -> Bool {
        switch action {
        case .scroll, .showLabels, .showGrid, .zoomGrid, .hideOverlay, .setMode: return true
        case .moveCursor(let target):
            if case .element = target { return false }
            return true
        default: return false
        }
    }

    /// Closing a tab, window or app, deleting what undo may not bring back, locking the screen: these always take the
    /// full wait. (A menu item, such as a pack's "File > Close Window", already waits `long`: it carries spoken text.)
    /// Text deletions the app's undo reverses are not destructive (NH-218): the Delete and Forward Delete keys alone or
    /// with Option ("backspace", "delete word") and deleting a unit ("delete the last sentence"). Command-Delete (move
    /// to the Trash in Finder) and a delete that names words are.
    public static func isDestructive(_ action: Action) -> Bool {
        switch action {
        case .closeTab, .closeWindow, .closeOtherTabs, .closeApp, .clearField: return true
        case .pressKey(let chord):
            if chord.key == .delete || chord.key == .forwardDelete { return !chord.modifiers.isSubset(of: [.option]) }
            return chord.modifiers.contains(.command) && (chord.key == .w || chord.key == .q)
        case .editText(let edit, _):
            if case .deletePhrase = edit { return true }
            return false
        case .system(let command): return command == .lockScreen
        default: return false
        }
    }

    /// True when a longer command starts with these words: a global or front-app pack phrase that begins with them and
    /// has more, or the words followed by a number still parsing as a command that takes no free text ("scroll down" +
    /// "five"; not "go to sleep" + "five", which only parses as a site name).
    public func extends(_ phrase: String, frontmost: String? = nil) -> Bool {
        let words = CommandGrammar.normalize(phrase)
        guard !words.isEmpty else { return false }
        let lead = words.joined(separator: " ") + " "
        if CommandGrammar.exact.keys.contains(where: { $0.hasPrefix(lead) }) { return true }
        if let frontmost, let pack = grammar.packs.phrases(for: frontmost), pack.keys.contains(where: { $0.hasPrefix(lead) }) {
            return true
        }
        guard let longer = grammar.match(phrase + " five", frontmost: frontmost) else { return false }
        return !longer.actions.carriesSpokenText
    }
}
