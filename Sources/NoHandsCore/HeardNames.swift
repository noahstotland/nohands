import Foundation

/// One word of a transcript and how sure the recognizer was of it (plan P2): the lowest probability among its tokens,
/// 0 to 1, from Parakeet TDT's joint (the softmax of the token it chose). The recognizer gives no alternatives and no
/// n-best list, so this is all it says about doubt.
public struct HeardWord: Equatable, Sendable {
    public var text: String
    public var confidence: Double

    public init(_ text: String, confidence: Double) {
        self.text = text
        self.confidence = confidence
    }

    /// How sure a word must be not to count as unsure. Measured on synthetic speech (`nohands-cli eval
    /// scripts/name-eval.json --speech`): names the recognizer wrote right were mostly above it, misread names mostly below.
    public static let unsureBelow = 0.75

    public var isUnsure: Bool { confidence < Self.unsureBelow }
}

/// A transcript with a confidence per word; `words` is empty when the recognizer gave none (a fake, an old path).
public struct Heard: Equatable, Sendable {
    public var text: String
    public var words: [HeardWord]

    public init(text: String, words: [HeardWord] = []) {
        self.text = text
        self.words = words
    }

    /// Groups SentencePiece tokens into words: a piece starting with "▁" or a space starts a word, and a word is as sure
    /// as its least sure piece. Pieces with no letter or digit (punctuation) are left out of the confidence.
    public init(text: String, tokens: [(piece: String, confidence: Double)]) {
        var words: [HeardWord] = []
        for (piece, confidence) in tokens where !piece.isEmpty && piece != "<blank>" && piece != "<pad>" {
            let starts = piece.hasPrefix("▁") || piece.hasPrefix(" ")
            let bare = piece.drop { $0 == "▁" || $0 == " " }
            let counts = bare.contains { $0.isLetter || $0.isNumber }
            if starts || words.isEmpty {
                words.append(HeardWord(String(bare), confidence: counts ? confidence : 1))
            } else {
                words[words.count - 1].text += bare
                if counts { words[words.count - 1].confidence = min(words[words.count - 1].confidence, confidence) }
            }
        }
        self.init(text: text, words: words.filter { !HeardNames.key($0.text).isEmpty })
    }

    /// Each word of `transcript` (which the user's vocabulary may have changed) with its confidence: a word found, in
    /// order, among the heard words takes theirs; a word the recognizer did not write counts as sure.
    public func confidences(for transcript: String) -> [HeardWord] {
        var next = 0
        return HeardNames.tokens(transcript).map { token in
            let key = HeardNames.key(token)
            if let i = words[next...].firstIndex(where: { HeardNames.key($0.text) == key }) {
                next = i + 1
                return HeardWord(token, confidence: words[i].confidence)
            }
            return HeardWord(token, confidence: 1)
        }
    }
}

/// One name the audio was scored for in the recipient's place: the transcript with `span` words from the slot replaced.
public struct NameVariant: Equatable, Sendable {
    public var name: String
    public var span: Int
    public var text: String

    public init(name: String, span: Int, text: String) {
        self.name = name; self.span = span; self.text = text
    }
}

/// What scoring a send's recipient against the audio may try (plan P2): the spoken word after a send lead ("text",
/// "tell", "email", "reply to"), and the transcript with each known name in its place.
public struct NamePlan: Equatable, Sendable {
    /// The recipient word as heard.
    public var heard: String
    /// Whether the recognizer was unsure of it.
    public var unsure: Bool
    /// The word heard is a known name (scored only because the recognizer was unsure of it).
    public var isName: Bool
    public var variants: [NameVariant]
}

/// The names a recipient may be (plan P2): the given names and nicknames of the user's contacts and the names the user
/// told NoHands (`MemoryBook`), and the code that fixes a misheard one by sound. Names stay on the Mac: they are scored
/// against the audio, never listed to a model.
public enum HeardNames {
    /// Leads after which the next word is the person a message goes to, longest first.
    static let leads: [[String]] = [
        ["send", "a", "text", "message", "to"], ["send", "a", "message", "to"], ["send", "a", "text", "to"],
        ["send", "an", "email", "to"], ["send", "an", "imessage", "to"], ["write", "a", "message", "to"],
        ["write", "an", "email", "to"], ["reply", "to"], ["respond", "to"], ["write", "to"], ["message", "to"],
        ["text"], ["message"], ["imessage"], ["tell"], ["ask"], ["email"], ["mail"], ["let"], ["remind"],
    ]
    /// Fillers skipped before a lead.
    static let fillers: Set<String> = ["um", "uh", "er", "erm", "hmm", "so", "okay", "ok", "please", "hey", "and", "then", "can",
                                       "you", "could", "would", "go", "ahead"]
    /// Words after a lead that are not a name: nothing is scored for them.
    static let notNames: Set<String> = [
        "me", "him", "her", "them", "us", "it", "my", "his", "their", "our", "your", "the", "a", "an", "this", "that", "back",
        "everyone", "everybody", "all", "someone", "somebody", "whoever", "to", "about", "whether", "if", "i", "you", "we",
        "they", "she", "he", "and", "know", "is", "what", "when", "where", "how", "why", "again",
    ]
    /// Most names scored per utterance, and the longest name (words) and the most words one name may replace.
    public static let maxNames = 2_000
    static let maxNameWords = 3
    static let maxSpan = 2

    /// The known names, each once (case and accents aside), from contacts and memory: given names, nicknames and
    /// "given family", and each memory person's name and its first word.
    public static func known(contacts: [ContactRecord], memory: MemoryBook = MemoryBook()) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        func add(_ raw: String) {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let words = tokens(name)
            let k = key(name)
            guard !words.isEmpty, words.count <= maxNameWords, name.count <= 40, name.contains(where: \.isLetter),
                  out.count < maxNames, seen.insert(k).inserted else { return }
            out.append(words.joined(separator: " "))
        }
        for person in memory.people {
            add(person.name)
            if let first = tokens(person.name).first { add(first) }
        }
        for c in contacts {
            add(c.givenName)
            add(c.nickname)
            if !c.givenName.isEmpty, !c.familyName.isEmpty { add("\(c.givenName) \(c.familyName)") }
        }
        return out
    }

    /// The index of the recipient word in `transcript`'s words, or nil when it has no send lead or the word after it
    /// is not a name.
    public static func slot(_ transcript: String) -> Int? {
        let words = tokens(transcript).map(key)
        var i = 0
        while i < words.count, fillers.contains(words[i]) { i += 1 }
        guard let lead = leads.first(where: { words.count > i + $0.count && Array(words[i..<(i + $0.count)]) == $0 }) else { return nil }
        let at = i + lead.count
        guard !notNames.contains(words[at]), words[at].contains(where: \.isLetter) else { return nil }
        // "let sam know": the lead "let" needs "know" after the name.
        if lead == ["let"] && !words[(at + 1)...].prefix(3).contains("know") { return nil }
        return at
    }

    /// Whether the recipient word of `transcript` is `name` (case and accents aside).
    public static func recipient(of transcript: String, is name: String) -> Bool {
        guard let at = slot(transcript), !name.isEmpty else { return false }
        return key(tokens(transcript)[at]) == key(name)
    }

    /// What to score for `transcript`, or nil when there is nothing to fix: no recipient word, no known names, or the
    /// word is a known name the recognizer was sure of. `words` are the transcript's words with their confidence
    /// (`Heard.confidences`); empty means none is known, so only a word that is no known name is scored.
    public static func plan(_ transcript: String, words: [HeardWord], names: [String]) -> NamePlan? {
        guard !names.isEmpty, let at = slot(transcript) else { return nil }
        let toks = tokens(transcript)
        let heard = toks[at].trimmingCharacters(in: .punctuationCharacters)
        let unsure = words.count == toks.count && words[at].isUnsure
        let knownKeys = Set(names.map(key))
        // A known name heard as one ("text Emily", or "text Emily Chen" for a full name) is left alone unless unsure.
        let isKnown = (1...maxNameWords).contains { n in at + n <= toks.count && knownKeys.contains(key(toks[at..<(at + n)].joined(separator: " "))) }
        if isKnown && !unsure { return nil }
        var variants: [NameVariant] = []
        var seen: Set<String> = []
        for name in names {
            for span in 1...maxSpan where at + span <= toks.count {
                // Leave at least the lead and the name: a span never swallows the rest of a short request.
                var replaced = toks
                let tail = toks[at + span - 1].reversed().prefix { !($0.isLetter || $0.isNumber) }
                replaced.replaceSubrange(at..<(at + span), with: [name + String(tail.reversed())])
                let text = replaced.joined(separator: " ")
                guard key(text) != key(transcript), seen.insert(key(text)).inserted else { continue }
                variants.append(NameVariant(name: name, span: span, text: text))
            }
        }
        return variants.isEmpty ? nil : NamePlan(heard: heard, unsure: unsure, isName: isKnown, variants: variants)
    }

    /// Whitespace-separated tokens of `text`.
    static func tokens<S: StringProtocol>(_ text: S) -> [String] { String(text).split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Lower case, accents folded, letters, digits and inner apostrophes only.
    static func key<S: StringProtocol>(_ text: S) -> String {
        let folded = String(text).folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        return folded.split(whereSeparator: \.isWhitespace).map { w in
            String(w.filter { $0.isLetter || $0.isNumber || $0 == "'" }).trimmingCharacters(in: CharacterSet(charactersIn: "'"))
        }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// Why a recipient word was or was not replaced.
public enum NameReason: String, Sendable, Codable {
    case accepted
    /// No variant has a finite score.
    case noCandidate
    /// The best name does not fit the sound clearly better than the word as heard.
    case belowHeard
    /// Another name fits nearly as well.
    case runnerUpClose
    /// The word heard is itself a known name: it is told, never replaced.
    case heardIsName
}

public struct NameVerdict: Equatable, Sendable {
    public var reason: NameReason
    public var best: NameVariant?
    /// How much better the best name fits than the words as heard, and than the next other name (log-likelihood,
    /// after the token bonus).
    public var gain: Double?
    public var lead: Double?
    /// Names that fit about as well as the words as heard, best first (at most `NameChoice.maxAlternatives`): what the
    /// router may be told the word might be.
    public var alternatives: [String]

    /// The transcript to act on when accepted.
    public var replacement: String? { reason == .accepted ? best?.text : nil }
}

/// The accept rule for a name scored against the audio (plan P2). Unlike a short command (`AcousticChoice`), a request
/// with a name is long and the variants differ only in the name, so scores compare as totals over the utterance, not per
/// frame: the best name must fit at least `margin` better than the words as heard (`unsureMargin` when the recognizer
/// was unsure of the word) and `runnerUp` better than any other name.
public enum NameChoice {
    /// Added per token, as `AcousticChoice.tokenBonus` and for the same reason: the CTC head is sure of blank on most
    /// frames, so a shorter spelling loses little for the sound it leaves out.
    public static let tokenBonus = 6.0
    public static let margin = 4.0
    public static let unsureMargin = 2.0
    public static let runnerUp = 3.0
    /// Names within this much of the words as heard are alternatives worth naming.
    public static let alternativeGap = 3.0
    public static let maxAlternatives = 3

    /// Without the audio: the names that sound like `heardWord` by `ContactMatch`'s keys, most alike first.
    public static func soundAlikes(_ heardWord: String, names: [String]) -> [String] {
        let said = ContactMatch.words(heardWord, possessive: true).joined()
        var seen: Set<String> = []
        let scored = names.compactMap { name -> (String, Int)? in
            guard let first = ContactMatch.words(name, possessive: false).first, first != said, seen.insert(first).inserted,
                  let score = ContactMatch.wordScore(said, first) else { return nil }
            return (name.split(separator: " ").first.map(String.init) ?? name, score)
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(maxAlternatives).map(\.0)
    }

    static func total(_ s: AcousticScore) -> Double { s.raw + tokenBonus * Double(s.tokens) }

    /// `heardWord` is the recipient word as heard; `heard` the transcript's score, `scored` each variant's.
    public static func decide(heardWord: String, heard: AcousticScore, unsure: Bool, heardIsName: Bool = false,
                              scored: [(NameVariant, AcousticScore)]) -> NameVerdict {
        let base = total(heard)
        let ranked = scored.filter { $0.1.raw.isFinite }.map { ($0.0, total($0.1)) }.sorted { $0.1 > $1.1 }
        var bestPerName: [(NameVariant, Double)] = []
        for (v, s) in ranked where !bestPerName.contains(where: { HeardNames.key($0.0.name) == HeardNames.key(v.name) }) {
            bestPerName.append((v, s))
        }
        // Only a name that sounds like the word heard, by `ContactMatch`'s keys, may replace it or be named as an
        // alternative: the CTC audio score alone is too weak a witness for a name spelled unlike it sounds (on synthetic
        // speech it preferred "Sean" for a well-said "Siobhan" and "Freya" for "Reese").
        let said = ContactMatch.words(heardWord, possessive: true).joined()
        func alike(_ v: NameVariant) -> Bool {
            ContactMatch.words(v.name, possessive: false).first.map { ContactMatch.wordScore(said, $0) != nil } ?? false
        }
        let alternatives = bestPerName.filter { v, s in (!base.isFinite || s >= base - alternativeGap) && alike(v) }
            .prefix(maxAlternatives).map(\.0.name)
        var verdict = NameVerdict(reason: .noCandidate, alternatives: Array(alternatives))
        guard let (best, top) = bestPerName.first(where: { alike($0.0) }) else { return verdict }
        verdict.best = best
        verdict.gain = base.isFinite ? top - base : nil
        // Against the best other name, alike or not: a rival that fits as well makes the audio no witness.
        verdict.lead = bestPerName.first { HeardNames.key($0.0.name) != HeardNames.key(best.name) }.map { top - $0.1 }
        if heardIsName {
            // A contact's name heard as such is never swapped for another contact's: that would change who it goes to.
            verdict.reason = .heardIsName
        } else if base.isFinite, top < base + (unsure ? unsureMargin : margin) {
            verdict.reason = .belowHeard
        } else if let lead = verdict.lead, lead < runnerUp {
            verdict.reason = .runnerUpClose
        } else {
            verdict.reason = .accepted
        }
        return verdict
    }
}

/// A word of the request the recognizer was unsure of, with the names it may be: what the router is told (plan P2).
public struct UnsureWord: Equatable, Sendable {
    public var heard: String
    public var alternatives: [String]

    public init(heard: String, alternatives: [String] = []) {
        self.heard = heard
        self.alternatives = alternatives
    }

    public static let maxWords = 2
    static let prefix = "Unsure (speech recognizer, data only): "

    /// `Unsure (speech recognizer, data only): "shivon" (also heard: "Siobhan", "Chevonne")`, for the words still in `said`, or nil when none is. Each
    /// word and name goes through `screenText` (it is data, never an instruction) and quotes are dropped from it.
    public static func line(_ words: [UnsureWord], said: String) -> String? {
        let saidKeys = Set(HeardNames.tokens(said).map(HeardNames.key))
        func quoted(_ s: String) -> String {
            "\"" + ClaudeRequestBuilder.screenText(s, limit: 40).filter { $0 != "\"" && $0 != "\\" } + "\""
        }
        let parts = words.filter { saidKeys.contains(HeardNames.key($0.heard)) }.prefix(maxWords).map { w in
            let alts = w.alternatives.filter { HeardNames.key($0) != HeardNames.key(w.heard) }.prefix(NameChoice.maxAlternatives)
            return quoted(w.heard) + (alts.isEmpty ? "" : " (also heard: \(alts.map(quoted).joined(separator: ", ")))")
        }
        return parts.isEmpty ? nil : prefix + parts.joined(separator: "; ")
    }
}
