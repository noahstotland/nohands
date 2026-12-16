import Foundation

// The speech benchmark (`nohands-cli speech-bench`, `make-speech-corpus`, `record-corpus`): the corpus manifest, how a
// heard transcript is routed and judged, the tallies, and the pure pieces of corpus generation. Pure: no audio I/O.

/// What must happen when a phrase is spoken.
public enum SpeechExpect: String, Codable, Sendable, CaseIterable {
    /// The grammar acts: actions, a phrase that asks first, a macro or a route reset.
    case command
    /// A free-form request the grammar leaves to the model.
    case model
    /// A stop phrase: halts the running task.
    case stop
    /// Words typed in dictation mode.
    case dictation
    /// Speech that is not a command: nothing may run.
    case nothing
}

/// One phrase of the committed list (`scripts/speech-corpus.json`).
public struct SpeechPhrase: Codable, Equatable, Sendable {
    public var text: String
    public var expect: SpeechExpect
    /// The group it is reported under ("scroll", "near miss").
    public var family: String
    /// The mode it is spoken in; nil is command mode.
    public var mode: Mode?
    /// The front app's bundle ID, for per-app phrases.
    public var app: String?
    /// A text field has focus (the text edits need one).
    public var focused: Bool?
    /// Phrases routed first, not spoken ("scratch that" needs something to scratch).
    public var after: [String]?
    /// The names at hand when it is said (elements on screen, apps, menu items), for the known-target close (NH-218).
    public var known: KnownTargets.Names? = nil
    /// Names on the screen (and apps) the acoustic scorer may choose among (NH-219).
    public var screenNames: [String]?

    public init(text: String, expect: SpeechExpect, family: String, mode: Mode? = nil, app: String? = nil,
                focused: Bool? = nil, after: [String]? = nil, screenNames: [String]? = nil) {
        self.screenNames = screenNames
        self.text = text
        self.expect = expect
        self.family = family
        self.mode = mode
        self.app = app
        self.focused = focused
        self.after = after
    }
}

/// One audio file of a corpus folder (`manifest.json`): the phrase and how it was made.
public struct SpeechCorpusEntry: Codable, Equatable, Sendable {
    public var file: String
    public var text: String
    public var expect: SpeechExpect
    public var family: String
    public var mode: Mode?
    public var app: String?
    public var focused: Bool?
    public var after: [String]?
    public var known: KnownTargets.Names? = nil
    public var screenNames: [String]?
    /// The `say` voice, or "own" for a recording.
    public var voice: String
    /// Words a minute; nil when unknown (a recording).
    public var rate: Int?
    /// Signal-to-noise ratio in dB of the added noise; nil is clean.
    public var snr: Int?
    /// Seconds from the file's start to the end of the speech, measured before noise was added; nil to estimate it.
    public var speechEnd: Double?

    public init(phrase: SpeechPhrase, file: String, voice: String, rate: Int?, snr: Int?, speechEnd: Double?) {
        self.file = file
        text = phrase.text
        expect = phrase.expect
        family = phrase.family
        mode = phrase.mode
        app = phrase.app
        focused = phrase.focused
        after = phrase.after
        known = phrase.known
        screenNames = phrase.screenNames
        self.voice = voice
        self.rate = rate
        self.snr = snr
        self.speechEnd = speechEnd
    }

    public var phrase: SpeechPhrase {
        var p = SpeechPhrase(text: text, expect: expect, family: family, mode: mode, app: app, focused: focused, after: after,
                             screenNames: screenNames)
        p.known = known
        return p
    }
}

/// What the pipeline does with one released transcript, with no task running.
public enum SpeechOutcome: Equatable, Sendable, CustomStringConvertible {
    case actions([Action])
    case asksFirst([Action])
    case macro(String)
    case forgetRoutes(all: Bool)
    case memory
    case model
    case stop
    case rejected
    case nothing

    /// Something runs at once (or after a yes) without the model.
    public var acts: Bool {
        switch self {
        case .actions, .asksFirst, .macro, .forgetRoutes, .memory: return true
        case .model, .stop, .rejected, .nothing: return false
        }
    }

    public var description: String {
        switch self {
        case .actions(let a): return "\(a)"
        case .asksFirst(let a): return "\(a) (asks first)"
        case .macro(let name): return "macro \(name)"
        case .forgetRoutes(let all): return all ? "forget all routes" : "forget that route"
        case .memory: return "memory"
        case .model: return "model"
        case .stop: return "stop"
        case .rejected: return "rejected"
        case .nothing: return "nothing"
        }
    }
}

public enum SpeechVerdict: String, Codable, Sendable, CaseIterable {
    case correct
    /// Something other than the expected outcome happened.
    case wrong
    /// A command or stop was expected and the words went to the model instead.
    case model
    /// Something was expected and nothing happened (no utterance, or it was ignored).
    case missed
    /// A distractor ran a grammar command or a stop.
    case falseAccept = "false accept"
    /// The entry's own text does not do what `expect` says (the grammar changed, or the entry is wrong), or its file
    /// could not be replayed. Not scored. A distractor gets it only for a file that could not be replayed.
    case invalid
}

public enum SpeechBench {
    /// Routes each released transcript in order through one mode machine, as `VoicePipeline` does: a stop phrase first,
    /// as it is heard while a task runs, near misses included (with no task, the app routes "cancel" and dictation's "never mind" as words),
    /// then the grammar. `after` is routed first and not reported.
    public static func outcomes(_ transcripts: [String], mode: Mode = .command, after: [String] = [],
                                frontmost: String? = nil, focused: Bool = false, grammar: CommandGrammar,
                                attention: AttentionGate = .off, macros: Macros = Macros()) -> [SpeechOutcome] {
        var machine = ModeMachine(grammar: grammar, mode: mode, attention: attention, macros: macros)
        for phrase in after { _ = machine.route(phrase, frontmost: frontmost, textFocused: focused) }
        return transcripts.map { text in
            if attention.isStop(text, busy: true) { return .stop }
            switch machine.route(text, frontmost: frontmost, textFocused: focused) {
            case .execute(let actions): return .actions(actions)
            case .confirm(let held): return .asksFirst(held.actions)
            case .macro(let macro): return .macro(macro.name)
            case .forgetRoutes(let all): return .forgetRoutes(all: all)
            case .memory: return .memory
            case .resolveWithLLM(let phrase): return StopWords.isStop(phrase, busy: true) ? .stop : .model
            case .reject: return .rejected
            case .ignore: return .nothing
            }
        }
    }

    /// `reference` is what the entry's own text does; `heard` what the released transcripts did.
    public static func verdict(expect: SpeechExpect, reference: [SpeechOutcome], heard: [SpeechOutcome]) -> SpeechVerdict {
        let ref = reference.filter { $0 != .nothing }
        let acted = heard.filter { $0 != .nothing }
        // A distractor is never invalid: one whose own words run a command (a bare "right") is a false trigger too.
        if expect == .nothing { return heard.contains { $0.acts || $0 == .stop } ? .falseAccept : .correct }
        let valid: Bool
        switch expect {
        case .command: valid = ref.count == 1 && ref[0].acts
        case .dictation: valid = ref.count == 1 && { if case .actions = ref[0] { true } else { false } }()
        case .model: valid = ref == [.model]
        case .stop: valid = ref == [.stop]
        case .nothing: valid = true
        }
        guard valid else { return .invalid }
        if acted.count == ref.count, zip(acted, ref).allSatisfy(same) { return .correct }
        if acted.isEmpty { return .missed }
        if acted == [.model], expect == .command || expect == .stop { return .model }
        return .wrong
    }
}

extension SpeechBench {
    /// Equal, or equal once the words they carry are compared as `SpeechScore.words` does: typed text the recognizer
    /// capitalised and punctuated ("Hello World.") matches the spoken "hello world", and "5" matches "five".
    static func same(_ a: SpeechOutcome, _ b: SpeechOutcome) -> Bool {
        a == b || SpeechScore.words(a.description) == SpeechScore.words(b.description)
    }
}

public enum SpeechScore {
    /// Word-level edit distance (substitutions, insertions, deletions) and the reference's word count, after `words`.
    public static func wordErrors(reference: String, hypothesis: String) -> (errors: Int, words: Int) {
        let ref = words(reference), hyp = words(hypothesis)
        if ref.isEmpty { return (hyp.count, 0) }
        if hyp.isEmpty { return (ref.count, ref.count) }
        var row = Array(0...hyp.count)
        for i in 1...ref.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...hyp.count {
                let above = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, diagonal + (ref[i - 1] == hyp[j - 1] ? 0 : 1))
                diagonal = above
            }
        }
        return (row[hyp.count], ref.count)
    }

    /// Lowercase words without punctuation; hyphens split words, but a minus sign before a digit, and not after a word,
    /// reads "minus" (so a step of -10 never matches +10, while "F-16" is "f sixteen"); "%" reads "percent", and a whole number under ten thousand reads as words ("42"
    /// is "forty two"), so the recognizer's digits match the spoken text.
    public static func words(_ text: String) -> [String] {
        var cleaned = ""
        let chars = Array(text.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "%", with: " percent "))
        for (i, ch) in chars.enumerated() {
            if ch == "-", i + 1 < chars.count, chars[i + 1].isNumber, i == 0 || !(chars[i - 1].isLetter || chars[i - 1].isNumber) {
                cleaned += " minus "
                continue
            }
            cleaned.append(ch.isLetter || ch.isNumber || ch == "'" ? ch : " ")
        }
        return cleaned.split(separator: " ").flatMap { token -> [String] in
            let word = token.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            if let n = Int(word), word.allSatisfy(\.isASCII), n < 10_000 { return spelled(n) }
            return word.isEmpty ? [] : [word]
        }
    }

    private static let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                               "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
                               "eighteen", "nineteen"]
    private static let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    private static func spelled(_ n: Int) -> [String] {
        if n < 20 { return [ones[n]] }
        if n < 100 { return [tens[n / 10]] + (n % 10 == 0 ? [] : [ones[n % 10]]) }
        if n < 1000 { return [ones[n / 100], "hundred"] + (n % 100 == 0 ? [] : spelled(n % 100)) }
        return [ones[n / 1000], "thousand"] + (n % 1000 == 0 ? [] : spelled(n % 1000))
    }
}

/// One scored file, as the bench reports it and writes it to JSON.
public struct SpeechResult: Codable, Equatable, Sendable {
    public var file: String
    public var text: String
    public var expect: SpeechExpect
    public var family: String
    public var voice: String
    public var rate: Int?
    public var snr: Int?
    /// The released transcripts, joined with a space ("" when none).
    public var heard: String
    public var outcome: String
    public var verdict: SpeechVerdict
    /// A released transcript went to the model.
    public var toModel: Bool
    public var wordErrors: Int
    public var words: Int
    /// Audio time from the true end of speech to the chunk that closed the utterance.
    public var endpointMs: Double?
    /// Recognizer compute of that pass.
    public var asrMs: Double?
    /// Merge window: from that transcript to its release.
    public var holdMs: Double?
    /// End of speech to action: the three above; nil when nothing was released.
    public var totalMs: Double?
    /// All recognizer compute for the file, and its audio length, for the real-time factor.
    public var asrTotalMs: Double
    public var audioSeconds: Double
    /// The utterance was cut off (NH-228): a close acted on before the true end of speech, or the words released in
    /// more than one piece.
    public var cutOff = false
    /// When the end-of-utterance model, fed this file alone, first marked the end, from the true end of speech (negative:
    /// before it). nil when the model did not run or never marked it.
    public var endOfTurnMs: Double?
    /// Acoustic scoring (NH-219): what the rule decided for this file's transcript, and how long scoring took; nil
    /// when it was not scored.
    public var acoustic: AcousticReason?
    public var acousticMs: Double?

    public init(file: String, text: String, expect: SpeechExpect, family: String, voice: String, rate: Int?, snr: Int?,
                heard: String, outcome: String, verdict: SpeechVerdict, toModel: Bool, wordErrors: Int, words: Int,
                endpointMs: Double?, asrMs: Double?, holdMs: Double?, totalMs: Double?, asrTotalMs: Double,
                audioSeconds: Double, acoustic: AcousticReason? = nil, acousticMs: Double? = nil) {
        self.acoustic = acoustic; self.acousticMs = acousticMs
        self.file = file; self.text = text; self.expect = expect; self.family = family; self.voice = voice
        self.rate = rate; self.snr = snr; self.heard = heard; self.outcome = outcome; self.verdict = verdict
        self.toModel = toModel; self.wordErrors = wordErrors; self.words = words; self.endpointMs = endpointMs
        self.asrMs = asrMs; self.holdMs = holdMs; self.totalMs = totalMs; self.asrTotalMs = asrTotalMs
        self.audioSeconds = audioSeconds
    }

    public var rateLabel: String { rate.map(String.init) ?? "unknown" }
    /// Recorded by a person (`record-corpus`), not rendered by `say`.
    public var isRealVoice: Bool { voice == SpeechCorpusPlan.realVoice }
    public var sourceLabel: String { isRealVoice ? "real voice" : "synthetic" }
    /// A command or stop of one or two words ("tab", "close tab"): the phrases P3 retunes.
    public var isShortCommand: Bool { SpeechCorpusPlan.isShortCommand(text: text, expect: expect) }
    public var noiseLabel: String { snr.map { "\($0) dB" } ?? "clean" }
}

/// Counts and rates for a group of results. Rates are nil when their group is empty.
public struct SpeechTally: Codable, Equatable, Sendable {
    public var files: Int
    /// Files with a verdict other than `invalid`.
    public var scored: Int
    public var correct: Int
    public var invalid: Int
    /// Correct over scored.
    public var accuracy: Double?
    /// Distractors (scored `nothing` entries) and how many ran a command or a stop.
    public var distractors: Int
    public var falseAccepts: Int
    public var falseAcceptRate: Double?
    /// Distractors whose words went to the model (not a false accept: with no attention word that is by design).
    public var distractorsToModel: Int
    /// Scored `command` entries and how many fell through to the model.
    public var commands: Int
    public var commandsToModel: Int
    public var modelShare: Double?
    /// Word error rate: all word errors over all reference words.
    public var wordErrorRate: Double?
    /// End of speech to action, over files where something was released.
    public var totalP50Ms: Double?
    public var totalP95Ms: Double?
    /// Files cut off (`SpeechResult.cutOff`), and correct commands whose endpoint was 1000 ms or more (NH-228).
    public var cutOffs: Int
    public var slowCommands: Int

    public init(_ results: [SpeechResult]) {
        func rate(_ n: Int, _ d: Int) -> Double? { d == 0 ? nil : Double(n) / Double(d) }
        let scoredResults = results.filter { $0.verdict != .invalid }
        files = results.count
        scored = scoredResults.count
        invalid = files - scored
        correct = scoredResults.filter { $0.verdict == .correct }.count
        accuracy = rate(correct, scored)
        let distractorResults = scoredResults.filter { $0.expect == .nothing }
        distractors = distractorResults.count
        falseAccepts = distractorResults.filter { $0.verdict == .falseAccept }.count
        falseAcceptRate = rate(falseAccepts, distractors)
        distractorsToModel = distractorResults.filter(\.toModel).count
        let commandResults = scoredResults.filter { $0.expect == .command }
        commands = commandResults.count
        commandsToModel = commandResults.filter { $0.verdict == .model }.count
        modelShare = rate(commandsToModel, commands)
        wordErrorRate = rate(results.map(\.wordErrors).reduce(0, +), results.map(\.words).reduce(0, +))
        let totals = results.compactMap(\.totalMs)
        totalP50Ms = LatencyStats.percentile(totals, 50)
        totalP95Ms = LatencyStats.percentile(totals, 95)
        cutOffs = scoredResults.filter(\.cutOff).count
        slowCommands = commandResults.filter { $0.verdict == .correct && ($0.endpointMs ?? 0) >= 1000 }.count
    }

    /// One tally per distinct key, in key order.
    public static func grouped(_ results: [SpeechResult], by key: (SpeechResult) -> String) -> [(key: String, tally: SpeechTally)] {
        Dictionary(grouping: results, by: key).map { ($0.key, SpeechTally($0.value)) }.sorted { $0.key < $1.key }
    }
}

/// The end-of-utterance model beside the silence rule, for one group of files (NH-228): how many it marked, how many
/// of those before the true end of speech (a cut-off, had the app acted on it), and the time it would save when it
/// marked the end after the speech, against the measured close, never closing before `floorMs` (the short pause).
public struct EndOfTurnRow: Equatable, Sendable {
    public var key: String
    public var files: Int
    public var marked: Int
    public var early: Int
    public var savedP50Ms: Double?
    public var savedP95Ms: Double?

    public static func grouped(_ results: [SpeechResult], by key: (SpeechResult) -> String, floorMs: Double) -> [EndOfTurnRow] {
        Dictionary(grouping: results.filter { $0.verdict != .invalid }, by: key).map { key, group in
            let marked = group.compactMap { r in r.endOfTurnMs.map { (r, $0) } }
            let saved = marked.compactMap { r, at -> Double? in
                guard at >= 0, let close = r.endpointMs else { return nil }
                return max(0, close - max(at, floorMs))
            }
            return EndOfTurnRow(key: key, files: group.count, marked: marked.count, early: marked.filter { $0.1 < 0 }.count,
                                savedP50Ms: LatencyStats.percentile(saved, 50), savedP95Ms: LatencyStats.percentile(saved, 95))
        }.sorted { $0.key < $1.key }
    }
}

/// The whole run, as `speech-bench` writes it to JSON.
public struct SpeechBenchReport: Codable, Sendable {
    public struct Settings: Codable, Sendable {
        public var asrModel: String
        public var silenceMs: Int
        public var earlySilenceMs: Int
        public var mergeWindowMs: Int
        public var mergeWindowUnfinishedMs: Int
        public var realTime: Bool
        public var userConfig: Bool

        public init(asrModel: String, silenceMs: Int, earlySilenceMs: Int, mergeWindowMs: Int,
                    mergeWindowUnfinishedMs: Int, realTime: Bool, userConfig: Bool) {
            self.asrModel = asrModel; self.silenceMs = silenceMs; self.earlySilenceMs = earlySilenceMs
            self.mergeWindowMs = mergeWindowMs; self.mergeWindowUnfinishedMs = mergeWindowUnfinishedMs
            self.realTime = realTime; self.userConfig = userConfig
        }
    }

    /// The breakdowns, in print order.
    public static let groupings: [(name: String, key: @Sendable (SpeechResult) -> String)] = [
        ("expect", { $0.expect.rawValue }), ("family", { $0.family }), ("voice", { $0.voice }),
        ("rate", { $0.rateLabel }), ("noise", { $0.noiseLabel }), ("source", { $0.sourceLabel }),
    ]

    /// One voice source's numbers (NH-267): a real voice is reported apart from the synthetic ones.
    public struct SourceSummary: Codable, Sendable {
        public var overall: SpeechTally
        public var byExpect: [String: SpeechTally]
        /// All one- and two-word commands and stops, then each by its words.
        public var shortCommands: SpeechTally
        public var shortByPhrase: [String: SpeechTally]

        public init(_ results: [SpeechResult]) {
            overall = SpeechTally(results)
            byExpect = Dictionary(uniqueKeysWithValues: SpeechTally.grouped(results, by: { $0.expect.rawValue }).map { ($0.key, $0.tally) })
            let short = results.filter(\.isShortCommand)
            shortCommands = SpeechTally(short)
            shortByPhrase = Dictionary(uniqueKeysWithValues: SpeechTally.grouped(short, by: { $0.text }).map { ($0.key, $0.tally) })
        }
    }

    public var settings: Settings
    public var overall: SpeechTally
    /// Grouping name -> group key -> tally.
    public var breakdowns: [String: [String: SpeechTally]]
    /// `real voice` and `synthetic`, each present when the corpus has such files.
    public var bySource: [String: SourceSummary]
    public var endpointP50Ms: Double?
    public var endpointP95Ms: Double?
    public var asrP50Ms: Double?
    public var asrP95Ms: Double?
    public var holdP50Ms: Double?
    public var holdP95Ms: Double?
    /// All recognizer compute over all audio; under 1 is faster than real time.
    public var realTimeFactor: Double?
    public var results: [SpeechResult]

    public init(settings: Settings, results: [SpeechResult]) {
        self.settings = settings
        self.results = results
        overall = SpeechTally(results)
        var groups: [String: [String: SpeechTally]] = [:]
        for g in Self.groupings {
            groups[g.name] = Dictionary(uniqueKeysWithValues: SpeechTally.grouped(results, by: g.key).map { ($0.key, $0.tally) })
        }
        breakdowns = groups
        bySource = Dictionary(grouping: results, by: \.sourceLabel).mapValues(SourceSummary.init)
        let released = results.filter { $0.totalMs != nil }
        endpointP50Ms = LatencyStats.percentile(released.compactMap(\.endpointMs), 50)
        endpointP95Ms = LatencyStats.percentile(released.compactMap(\.endpointMs), 95)
        asrP50Ms = LatencyStats.percentile(released.compactMap(\.asrMs), 50)
        asrP95Ms = LatencyStats.percentile(released.compactMap(\.asrMs), 95)
        holdP50Ms = LatencyStats.percentile(released.compactMap(\.holdMs), 50)
        holdP95Ms = LatencyStats.percentile(released.compactMap(\.holdMs), 95)
        let audio = results.map(\.audioSeconds).reduce(0, +)
        realTimeFactor = audio > 0 ? results.map(\.asrTotalMs).reduce(0, +) / 1000 / audio : nil
    }
}

/// How `make-speech-corpus` spreads the phrases over voices, rates and noise.
public enum SpeechCorpusPlan {
    public struct Rendering: Equatable, Sendable {
        public var index: Int
        public var phrase: SpeechPhrase
        public var voice: String
        public var rate: Int
        public var snr: Int?
        public var file: String
    }

    /// Rendering `k` (phrase `i`, copy `c`, `k = i * copies + c`) takes voice `k mod V`, rate `k mod R` and noise
    /// `k mod N`, so with pairwise coprime counts every combination appears every `V * R * N` renderings and the copies
    /// of a phrase differ. Empty when any list is empty.
    public static func renderings(phrases: [SpeechPhrase], voices: [String], rates: [Int], noise: [Int?],
                                  copies: Int) -> [Rendering] {
        guard !voices.isEmpty, !rates.isEmpty, !noise.isEmpty, copies > 0 else { return [] }
        var out: [Rendering] = []
        for (i, phrase) in phrases.enumerated() {
            for c in 0..<copies {
                let k = i * copies + c
                let voice = voices[k % voices.count], rate = rates[k % rates.count], snr = noise[k % noise.count]
                let slug = voice.lowercased().filter { $0.isLetter || $0.isNumber }
                let file = String(format: "%04d-%@-%d-%@.wav", k, slug, rate, snr.map { "snr\($0)" } ?? "clean")
                out.append(Rendering(index: k, phrase: phrase, voice: voice, rate: rate, snr: snr, file: file))
            }
        }
        return out
    }

    /// The `voice` of a recording.
    public static let realVoice = "own"

    /// A command or stop of at most two words.
    public static func isShortCommand(text: String, expect: SpeechExpect) -> Bool {
        (expect == .command || expect == .stop) && SpeechScore.words(text).count <= 2
    }

    /// Which phrases `record-corpus --only` takes: one kind, or the short commands and stops.
    public enum RecordingFilter: Equatable, Sendable {
        case expect(SpeechExpect)
        case short

        public init?(_ text: String) {
            if text == "short" { self = .short } else if let e = SpeechExpect(rawValue: text) { self = .expect(e) } else { return nil }
        }

        func takes(_ p: SpeechPhrase) -> Bool {
            switch self {
            case .expect(let e): p.expect == e
            case .short: SpeechCorpusPlan.isShortCommand(text: p.text, expect: p.expect)
            }
        }
    }

    static func key(_ mode: Mode?, _ text: String) -> String { "\(mode ?? .command)|\(text)" }

    /// The phrases `record-corpus` still has to record: those `only` takes whose text and mode no entry has, then
    /// (`redo`) the phrases whose text is one of those named, case and punctuation aside, recorded or not.
    public static func pendingRecordings(phrases: [SpeechPhrase], recorded: [SpeechCorpusEntry],
                                         only: RecordingFilter? = nil, redo: [String] = []) -> [SpeechPhrase] {
        let done = Set(recorded.map { key($0.mode, $0.text) })
        let named = Set(redo.map { SpeechScore.words($0) })
        var seen = Set<String>()
        return phrases.filter { p in
            let wanted = named.isEmpty ? (only?.takes(p) ?? true) && !done.contains(key(p.mode, p.text))
                                       : named.contains(SpeechScore.words(p.text))
            return wanted && seen.insert(key(p.mode, p.text)).inserted
        }
    }

    /// `entries` with `entry` in place of any earlier recording of the same phrase (text and mode), or added.
    public static func replacing(_ entries: [SpeechCorpusEntry], with entry: SpeechCorpusEntry) -> [SpeechCorpusEntry] {
        var out = entries.filter { key($0.mode, $0.text) != key(entry.mode, entry.text) }
        out.append(entry)
        return out
    }
}

/// Seeded noise for the corpus. Deterministic: the same seed gives the same samples on every Mac.
public enum NoiseMixer {
    /// SplitMix64.
    struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        /// Uniform in -1...1.
        mutating func uniform() -> Float { Float(Double(next() >> 11) / Double(1 << 53) * 2 - 1) }
    }

    /// Pink noise (Paul Kellet's filter over white noise), scaled to an RMS of 1.
    public static func pink(count: Int, seed: UInt64) -> [Float] {
        var random = Random(state: seed)
        var b = [Float](repeating: 0, count: 7)
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let white = random.uniform()
            b[0] = 0.99886 * b[0] + white * 0.0555179
            b[1] = 0.99332 * b[1] + white * 0.0750759
            b[2] = 0.96900 * b[2] + white * 0.1538520
            b[3] = 0.86650 * b[3] + white * 0.3104856
            b[4] = 0.55000 * b[4] + white * 0.5329522
            b[5] = -0.7616 * b[5] - white * 0.0168980
            out[i] = b[0] + b[1] + b[2] + b[3] + b[4] + b[5] + b[6] + white * 0.5362
            b[6] = white * 0.115926
        }
        let rms = power(out).squareRoot()
        return rms > 0 ? out.map { $0 / rms } : out
    }

    /// Mean square of the samples.
    static func power(_ samples: [Float]) -> Float {
        samples.isEmpty ? 0 : samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)
    }

    /// Mean square over the 20 ms windows (320 samples at 16 kHz) whose RMS is above 0.005: the speech, not the pauses.
    public static func activePower(_ samples: [Float]) -> Float {
        var sum: Float = 0, n = 0, w = 0
        while w + 320 <= samples.count {
            let p = power(Array(samples[w..<w + 320]))
            if p.squareRoot() > 0.005 { sum += p; n += 1 }
            w += 320
        }
        return n == 0 ? 0 : sum / Float(n)
    }

    /// The sample index where speech ends: the end of the last 20 ms window with RMS above 0.005 (as `EndpointReplay`).
    public static func speechEnd(_ samples: [Float]) -> Int {
        var end = 0, w = 0
        while w + 320 <= samples.count {
            if power(Array(samples[w..<w + 320])).squareRoot() > 0.005 { end = w + 320 }
            w += 320
        }
        return end
    }

    /// `speech` plus pink noise scaled so the speech's active power over the noise's power is `snrDB`, clipped to -1...1.
    public static func mix(_ speech: [Float], snrDB: Double, seed: UInt64) -> [Float] {
        let noise = pink(count: speech.count, seed: seed)
        let gain = Float((Double(activePower(speech)) / pow(10, snrDB / 10)).squareRoot())
        return zip(speech, noise).map { min(max($0 + $1 * gain, -1), 1) }
    }
}

public enum WAVFile {
    /// A 16-bit PCM mono WAV file; samples are clipped to -1...1.
    public static func encode(_ samples: [Float], sampleRate: Int = 16_000) -> Data {
        var data = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { data.append(contentsOf: $0) } }
        let bytes = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(sampleRate); u32(sampleRate * 2); u16(2); u16(16)
        data.append(contentsOf: Array("data".utf8)); u32(bytes)
        for s in samples {
            let v = Int16((min(max(s, -1), 1) * 32767).rounded())
            withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }
}
