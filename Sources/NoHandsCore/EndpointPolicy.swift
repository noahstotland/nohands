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
        var phrase = transcript
        switch attention.check(transcript) {
        case .off: break
        case .addressed(let rest): phrase = rest
        case .wordOnly, .notAddressed: return .long
        }
        if UtteranceMerger.isUnfinished(phrase) { return .long }
        let plain = grammar.match(phrase, frontmost: frontmost)
        let ifFocused = grammar.match(phrase, frontmost: frontmost, textFocused: true)
        let hit = plain == ifFocused || !textFocused() ? plain : ifFocused
        guard let hit else { return macros.match(phrase) != nil ? .middle : .long }
        let actions = hit.actions
        var nearMiss = false
        if case .approximate = hit.kind { nearMiss = true }
        // A name that is one whole known name is finished: nothing longer can follow it (NH-218). Never for a near miss,
        // a phrase that asks first or a destructive one.
        if hit.confirm == nil, !actions.contains(where: Self.isDestructive), !nearMiss,
           known.closes(actions) { return .middle }
        if actions.carriesSpokenText || CommandGrammar.opensRewrite(phrase) { return .long }
        if hit.confirm != nil || actions.contains(where: Self.isDestructive) { return .held }
        // A near miss ("hide grit") never closes on the short pause: more audio may still correct the word.
        if nearMiss { return .middle }
        if actions.allSatisfy(Self.isEasyToUndo), !extends(phrase, frontmost: frontmost) { return .short }
        return .middle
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
