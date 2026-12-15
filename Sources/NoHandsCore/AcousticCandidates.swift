import Foundation

/// Where an acoustic candidate came from (NH-219).
public enum AcousticSource: String, Codable, Sendable {
    /// A grammar phrase: the global table, a fixed pattern, a numbered command, the front app's pack.
    case command
    /// A name-taking command with a known name in its slot ("click Pricing", "open Figma").
    case name
    /// A stop phrase, offered only while a task runs.
    case stop
}

/// One phrase the audio may be scored against, worked out from the grammar so the accept rule needs no grammar.
public struct AcousticCandidate: Equatable, Sendable {
    /// The words that replace the transcript when the candidate is accepted.
    public var text: String
    public var source: AcousticSource
    /// What it does, described: candidates that do the same thing ("go back", "back") are not each other's runner-up.
    public var outcome: String
    /// It needs the exact words (NH-191's refused classes: it closes, quits, deletes, sends, locks, presses Return or
    /// Space, changes a held state, or asks first): acoustic scoring never yields it.
    public var refused: Bool
    /// The actions it runs, when known: one that runs a refused phrase's actions is refused too.
    public var actions: [Action]

    public init(text: String, source: AcousticSource, outcome: String, refused: Bool, actions: [Action] = []) {
        self.text = text
        self.source = source
        self.outcome = outcome
        self.refused = refused
        self.actions = actions
    }
}

/// What the candidate set is built from, gathered off the audio path: the mode, the front app, the names the user may
/// say (visible element names from a kept read that is still fresh, app names, the user's `vocabulary`) and whether a
/// task runs, whether NoHands is speaking, and whether an answer is awaited. Screen names are used on the Mac for this and sent nowhere.
public struct AcousticContext: Equatable, Sendable {
    public var mode: Mode
    public var frontmost: String?
    public var screenNames: [String]
    public var appNames: [String]
    public var vocabulary: [String]
    public var taskRunning: Bool
    /// NoHands is speaking, or stopped less than `SpeakerRule.ownVoiceTail` ago: the words may be its own echo, which
    /// the echo check must see as heard.
    public var speaking: Bool
    /// A task or a confirm waits for an answer ("continue", "yes"): the words are a reply, not a command.
    public var awaitingAnswer: Bool

    public init(mode: Mode = .command, frontmost: String? = nil, screenNames: [String] = [], appNames: [String] = [],
                vocabulary: [String] = [], taskRunning: Bool = false, speaking: Bool = false, awaitingAnswer: Bool = false) {
        self.speaking = speaking
        self.awaitingAnswer = awaitingAnswer
        self.mode = mode
        self.frontmost = frontmost
        self.screenNames = screenNames
        self.appNames = appNames
        self.vocabulary = vocabulary
        self.taskRunning = taskRunning
    }
}

/// When to score an utterance's audio against a closed set of phrases, and which phrases (NH-219).
public enum AcousticCandidates {
    /// Longest utterance (seconds of audio) and transcript (words) that are scored: commands are short.
    public static let maxSeconds = 3.0
    public static let maxWords = 5
    /// Most candidates scored per utterance, and most names taken from each source.
    public static let cap = 1500
    static let maxNames = 150
    /// A name of more words or characters than this is not something a user says to click it.
    static let maxNameWords = 4
    static let maxNameCharacters = 40

    /// Name-taking leads, longest first, and the names their slot takes.
    static let nameLeads: [(lead: [String], apps: Bool)] = [
        (["double", "click"], false), (["right", "click"], false), (["triple", "click"], false),
        (["middle", "click"], false), (["click"], false), (["open"], true),
    ]

    /// Stop phrases offered while a task runs (each one is a stop by `StopWords.isStop`).
    static let stopPhrases = ["stop", "stop it", "stop that", "cancel", "cancel that", "never mind", "abort", "halt",
                              "no stop", "stop the task"].filter(StopWords.isStop)

    /// Numbered commands and the numbers they take (written in digits, as the recognizer writes them).
    static let numbered: [(head: String, range: ClosedRange<Int>)] = [
        ("click", 1...99), ("double click", 1...99), ("right click", 1...99), ("move to", 1...99),
        ("zoom", 1...80), ("tab", 1...9), ("switch to tab", 1...9),
        ("volume up", 1...10), ("volume down", 1...10),
    ]

    /// Whether `transcript` should be scored: command mode, short audio and few words, not a stop, a macro or a grammar
    /// command as heard. A name-taking command as heard ("click for the two") is scored when its name is not one of the
    /// known names and some are known.
    public static func shouldScore(_ transcript: String, seconds: Double, context: AcousticContext, grammar: CommandGrammar,
                                   macros: Macros = Macros()) -> Bool {
        let words = CommandGrammar.normalize(transcript)
        guard context.mode == .command, !context.speaking, !context.awaitingAnswer, !words.isEmpty, words.count <= maxWords, seconds <= maxSeconds,
              !StopWords.isStop(transcript, busy: context.taskRunning), macros.match(transcript) == nil else { return false }
        guard let hit = grammar.match(transcript, frontmost: context.frontmost) else { return true }
        if case .approximate = hit.kind { return true }
        // A number heard ("click on 5", "move to 12") is a command as heard: the scorer never picks another label or cell.
        guard !byNumber(hit.actions, moves: true), let (lead, name) = nameSlot(transcript) else { return false }
        let known = names(for: lead, context)
        return !known.isEmpty && !known.contains { CommandGrammar.normalize($0) == name }
    }

    /// The candidates for `transcript`, ranked and capped: stop phrases while a task runs, then the transcript's lead with
    /// each known name when it starts with a name-taking lead (screen names, then the user's words, then apps), then the
    /// front app's pack, the global phrases and the numbered commands. Duplicates keep their first place.
    public static func build(for transcript: String, context: AcousticContext, grammar: CommandGrammar,
                             cap: Int = AcousticCandidates.cap) -> [AcousticCandidate] {
        var out: [AcousticCandidate] = []
        var seen: Set<String> = []
        let pack = packCandidates(context.frontmost, grammar: grammar)
        // What a refused phrase does is refused by any other name too ("undo" is Mail's "undo send"), as NH-191 does.
        let refusedActions = CommandGrammar.globalRefusedActions + pack.filter(\.refused).map(\.actions)
        func add(_ candidate: AcousticCandidate) {
            let key = CommandGrammar.normalize(candidate.text).joined(separator: " ")
            // A stop phrase ("cancel") competes only as a stop, so only while a task runs.
            guard out.count < cap, !key.isEmpty, candidate.source == .stop || !StopWords.isStop(candidate.text),
                  seen.insert(key).inserted else { return }
            var candidate = candidate
            if !candidate.actions.isEmpty, refusedActions.contains(candidate.actions) { candidate.refused = true }
            // A numbered click (also from a screen name such as "Seven") presses whatever has that number, unchecked.
            if byNumber(candidate.actions, moves: false) { candidate.refused = true }
            out.append(candidate)
        }
        if context.taskRunning {
            for phrase in stopPhrases { add(AcousticCandidate(text: phrase, source: .stop, outcome: "stop", refused: false)) }
        }
        if let (lead, _) = nameSlot(transcript) {
            for name in names(for: lead, context) {
                let text = (lead + [name]).joined(separator: " ")
                if let candidate = command(text, source: .name, grammar: grammar, frontmost: context.frontmost) { add(candidate) }
            }
        }
        for candidate in pack + globalCandidates { add(candidate) }
        return out
    }

    /// The front app's pack phrases, in order.
    static func packCandidates(_ app: String?, grammar: CommandGrammar) -> [AcousticCandidate] {
        guard let app else { return [] }
        let asks = grammar.packs.confirms(for: app)
        return (grammar.packs.phrases(for: app) ?? [:]).sorted(by: { $0.key < $1.key }).map { phrase, actions in
            let refused = !CommandGrammar.allowsNear(phrase, actions, asksFirst: asks.contains(phrase))
            return AcousticCandidate(text: phrase, source: .command, outcome: "\(actions)", refused: refused, actions: actions)
        }
    }

    /// The global table, the fixed pattern phrases and the numbered commands, worked out once.
    static let globalCandidates: [AcousticCandidate] = {
        let plain = CommandGrammar(packs: PackSet([]))
        let table = CommandGrammar.globalNearCandidates.sorted { $0.phrase.text < $1.phrase.text }.map { near in
            let phrase = near.phrase.text
            let refused = !CommandGrammar.allowsNear(phrase, near.payload, asksFirst: CommandGrammar.confirmed.contains(phrase))
            return AcousticCandidate(text: phrase, source: .command, outcome: "\(near.payload)", refused: refused, actions: near.payload)
        }
        let numbers = numbered.flatMap { head, range in
            range.compactMap { n in command("\(head) \(n)", source: .command, grammar: plain, frontmost: nil) }
        }
        return table + numbers
    }()

    /// The actions click or drag by number, label or point (`moves`: or move the pointer by number). Nothing checks what
    /// is under a number, so it must be heard as said.
    static func byNumber(_ actions: [Action], moves: Bool) -> Bool {
        actions.contains { action in
            switch action {
            case .click(.numbered, _, _), .click(.label, _, _), .click(.point, _, _), .drag: return true
            case .moveCursor(.numbered), .moveCursor(.label), .moveCursor(.point): return moves
            default: return false
            }
        }
    }

    /// `text` as the grammar does it, or nil when it does nothing.
    static func command(_ text: String, source: AcousticSource, grammar: CommandGrammar, frontmost: String?) -> AcousticCandidate? {
        guard let hit = grammar.match(text, frontmost: frontmost) else { return nil }
        // The refused check reads the grammar's words, as a screen name keeps its case ("click Close"), and adds what a
        // guessed click may not reach by name, as NH-191 does (Don't Save, Log Out, Restart, "Close…").
        let words = CommandGrammar.normalize(text).joined(separator: " ")
        let refused = !CommandGrammar.allowsNear(words, hit.actions, asksFirst: hit.confirm != nil)
            || grammar.inflectedRefuses(hit.actions, frontmost: frontmost)
        return AcousticCandidate(text: text, source: source, outcome: "\(hit.actions)", refused: refused, actions: hit.actions)
    }

    /// The name-taking lead `transcript` starts with and the words after it, in the grammar's words.
    static func nameSlot(_ transcript: String) -> (lead: [String], name: [String])? {
        let words = CommandGrammar.normalize(CommandCanonical.fold(CommandCanonical.tidy(transcript)))
        for (lead, _) in nameLeads where words.count > lead.count && words.starts(with: lead) {
            return (lead, Array(words.dropFirst(lead.count)))
        }
        return nil
    }

    /// The known names a lead's slot takes, usable ones only, each once: screen names or app names, and the user's words.
    static func names(for lead: [String], _ context: AcousticContext) -> [String] {
        let apps = nameLeads.first { $0.lead == lead }?.apps ?? false
        var seen: Set<[String]> = []
        let listed = (apps ? context.appNames : context.screenNames).prefix(maxNames) + context.vocabulary.prefix(maxNames)
        return listed.compactMap { raw in
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let words = CommandGrammar.normalize(name)
            guard !words.isEmpty, words.count <= maxNameWords, name.count <= maxNameCharacters,
                  name.contains(where: \.isLetter), seen.insert(words).inserted else { return nil }
            return name
        }
    }

    /// A phrase as the CTC model writes it, for scoring: letters, digits, apostrophes and single spaces, the first
    /// letter capitalized. The free transcript and every candidate are scored in this form, so neither gains or loses
    /// by punctuation or by the first word's case.
    public static func written(_ text: String) -> String {
        let kept = String(text.map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " })
        let words = kept.split(separator: " ").joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}
