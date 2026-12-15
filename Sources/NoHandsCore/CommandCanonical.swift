import Foundation

/// The forms of a transcript the grammar tries before it gives up on an exact phrase. `tidy` drops words that are never
/// part of a command and keeps every other word as spoken; `fold` is the matching form (lowercase, no diacritics, word
/// joins and the recognizer's compound spellings undone), tried only when the tidy words did not parse, so typed
/// payloads keep their hyphens and accents whenever the plain words already worked.
public enum CommandCanonical {
    static let hesitations: Set<String> = ["uh", "um", "umm", "uhm", "er", "erm", "ah", "hmm", "mm"]
    static let leadFillers: Set<String> = ["okay", "ok", "please", "so", "now", "just", "alright"]
    private static let trailFillers: Set<String> = ["please", "thanks"]
    /// Leads whose following words are the user's own text (typed, spelled, or looked up in a field, a menu or a
    /// page): nothing after them is dropped, so "go after thanks" keeps its "thanks".
    private static let verbatimLeads: Set<String> = [
        "type", "spell", "select", "delete", "replace", "menu", "find", "search", "translate", "rewrite", "say",
    ]

    /// Leads whose following words are a name (a click target, words on the page): only a closing "please" is dropped
    /// after them, so "click no thanks" keeps its "thanks".
    private static let nameLeads: Set<String> = ["click", "double", "triple", "right", "middle", "left", "scroll"]

    /// How many of `words` (already bare) are a lead whose following words are the user's own text: 1 for `type`,
    /// `spell`, `select`, …, 2 for `go before` and `go after`, 0 for anything else.
    static func verbatimLeadLength(_ words: [String]) -> Int {
        guard let first = words.first else { return 0 }
        if verbatimLeads.contains(first) { return 1 }
        return first == "go" && words.count > 1 && ["before", "after"].contains(words[1]) ? 2 : 0
    }

    /// The word lowercased with surrounding punctuation trimmed, for comparing against the word lists.
    private static func bare(_ word: Substring) -> String {
        word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:\"'"))
    }

    /// Drops hesitations ("uh", "um"), a leading run of politeness and openers ("okay", "please", "so"), and a closing
    /// "please", "thanks" or "thank you". After `click`, `scroll`, `go to` and the `nameLeads` given (an app's typing
    /// leads, such as Slack's "jump to"), whose words may be a name, only a closing "please" is dropped. After a lead
    /// that takes the user's own words (`type`, `spell`, `select`, `delete`, `replace`, `go before`, `find`, …) nothing
    /// is dropped. The transcript is kept when nothing would be left.
    public static func tidy(_ transcript: String, nameLeads extra: [[String]] = []) -> String {
        var words = transcript.split(whereSeparator: { $0.isWhitespace })[...]
        while let first = words.first, hesitations.contains(bare(first)) || leadFillers.contains(bare(first)) { words = words.dropFirst() }
        if verbatimLeadLength(words.prefix(2).map(bare)) > 0 { return words.joined(separator: " ") }
        var kept = words.filter { !hesitations.contains(bare($0)) }
        let lead = kept.prefix(4).map(bare)
        let names = lead.first.map(nameLeads.contains) == true || lead.starts(with: ["go", "to"])
            || extra.contains { !$0.isEmpty && lead.starts(with: $0) }
        while let last = kept.last {
            if bare(last) == "please" || (!names && trailFillers.contains(bare(last))) { kept.removeLast(); continue }
            if !names, kept.count >= 2, bare(last) == "you", bare(kept[kept.count - 2]) == "thank" { kept.removeLast(2); continue }
            break
        }
        return kept.isEmpty ? transcript : kept.joined(separator: " ")
    }

    /// Word runs the recognizer writes differently from the grammar that are not a phrase's own compound (those come
    /// from the phrase table: `compounds`).
    private static let compounds: [([String], [String])] = [(["left", "click"], ["click"]), (["nevermind"], ["never", "mind"])]
    private static let joiners: Set<Character> = ["-", "\u{2013}", "\u{2014}", ":"]

    /// Lowercase, diacritics folded, ASR punctuation dropped, a hyphen, dash or colon between two word characters a
    /// space ("Right-click", "Command-S", "wi-fi"), then "left click" to "click" and "nevermind" to "never mind".
    /// After a lead that takes the user's words (`type`, `spell`, `go to`, `search`, …) only the lead is folded, so
    /// "Type: café" still types "café" and "spell kilo é" still fails.
    public static func fold(_ transcript: String) -> String {
        let raw = transcript.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let leadWords = payloadLead(raw.prefix(2).map(foldAll))
        guard leadWords > 0 else { return foldAll(transcript) }
        return ([foldAll(raw.prefix(leadWords).joined(separator: " "))] + raw.dropFirst(leadWords)).joined(separator: " ")
    }

    /// How many leading words (folded) are a lead whose following words are kept as spoken: a verbatim lead, plus "to",
    /// "for", "before" or "after" when that is the second word, or "go to", "go before", "go after". 0 for any other
    /// start ("Go full-screen" is folded whole).
    private static func payloadLead(_ words: [String]) -> Int {
        guard let lead = words.first?.split(separator: " ").first.map(String.init) else { return 0 }
        let second = words.count > 1 ? words[1] : ""
        if verbatimLeads.contains(lead) { return ["to", "for", "before", "after"].contains(second) ? 2 : 1 }
        return lead == "go" && ["to", "before", "after"].contains(second) ? 2 : 0
    }

    /// Hesitation and backchannel sounds: never a command on their own ("Hmm." is not "home").
    private static let backchannels: Set<String> = [
        "uh", "uhh", "um", "umm", "uhm", "er", "erm", "ah", "ahh", "aah", "oh", "ohh", "ooh", "eh", "huh",
    ]

    /// Whether every word is a hesitation or backchannel sound: one of `backchannels`, or only h and m with an m in it
    /// ("hm", "hmm", "mm", "mhm", "mm-hmm", "uh-huh"). "yeah", "okay" and "home" are words.
    public static func isBackchannel(_ transcript: String) -> Bool {
        let words = transcript.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "-" })
            .map { $0.filter { !$0.isPunctuation } }.filter { !$0.isEmpty }
        return !words.isEmpty && words.allSatisfy { w in
            backchannels.contains(w) || (w.contains("m") && w.allSatisfy { $0 == "h" || $0 == "m" })
        }
    }

    /// Joins and splits the words of a folded transcript to the phrase table's spelling: two neighbours whose
    /// concatenation is a word of `vocabulary` become that word ("scroll back" to "scrollback", "back space"), and a word
    /// that is not one but is two of them run together, next to each other in some phrase, becomes the two
    /// ("lockscreen", "pagedown"). After a lead whose words are kept as spoken (`type`, `go to`, …) only the lead is
    /// looked at.
    public static func compounds(_ folded: String, vocabulary: PhraseVocabulary) -> String {
        var tokens = folded.split(separator: " ").map(String.init)
        let lead = payloadLead(Array(tokens.prefix(2)))
        let end = lead > 0 ? lead : tokens.count
        var out: [String] = []
        var i = 0
        while i < end {
            let word = tokens[i]
            if i + 1 < end, vocabulary.words.contains(word + tokens[i + 1]) {
                out.append(word + tokens[i + 1])
                i += 2
                continue
            }
            if !vocabulary.words.contains(word), let pair = vocabulary.split(word) {
                out += pair
            } else {
                out.append(word)
            }
            i += 1
        }
        tokens.replaceSubrange(0..<end, with: out)
        return tokens.joined(separator: " ")
    }

    /// The transcript with its first word (after leading hesitations and openers such as "okay") in its base form
    /// ("Dragged 5 to 12." to "drag 5 to 12."), every other word as spoken, when the word is not in `starts` and a base
    /// form of it is: `-ied` to `-y`, `-ed`, `-d`, `-ed` with a doubled consonant, `-ies` to `-y`, `-es`, `-s`, in that
    /// order. Never to a stop word: "stopped" stays a stop. nil when nothing changes. Run before `tidy`, so the base
    /// verb's own rules for closing words apply ("clicked no thanks" keeps its "thanks").
    public static func baseVerb(_ transcript: String, starts: Set<String>) -> String? {
        var words = transcript.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let at = words.firstIndex(where: { !hesitations.contains(bare(Substring($0))) && !leadFillers.contains(bare(Substring($0))) })
        else { return nil }
        let first = bare(Substring(words[at]))
        guard first.count > 3, !starts.contains(first) else { return nil }
        func drop(_ suffix: String) -> String? { first.hasSuffix(suffix) ? String(first.dropLast(suffix.count)) : nil }
        let doubled = drop("ed").flatMap { s in s.count > 2 && s.last == s.dropLast().last ? String(s.dropLast()) : nil }
        let forms = [drop("ied").map { $0 + "y" }, drop("ed"), drop("d"), doubled, drop("ies").map { $0 + "y" }, drop("es"), drop("s")]
        guard let base = forms.compactMap({ $0 }).first(where: starts.contains), !stopVerbs.contains(base) else { return nil }
        let trailing = words[at].reversed().prefix { !$0.isLetter && !$0.isNumber }
        words[at] = base + String(trailing.reversed())
        return words.joined(separator: " ")
    }

    private static let stopVerbs: Set<String> = ["stop", "cancel", "halt", "abort"]


    private static func foldAll(_ transcript: String) -> String {
        let chars = Array(transcript.lowercased().folding(options: .diacriticInsensitive, locale: nil))
        var split = ""
        for (i, c) in chars.enumerated() {
            let joins = joiners.contains(c) && i > 0 && i + 1 < chars.count
                && (chars[i - 1].isLetter || chars[i - 1].isNumber) && (chars[i + 1].isLetter || chars[i + 1].isNumber)
            split.append(joins ? " " : c)
        }
        var tokens = split.split(whereSeparator: { $0.isWhitespace })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:\"")) }.filter { !$0.isEmpty }
        var i = 0
        while i < tokens.count {
            if let (from, to) = compounds.first(where: { tokens[i...].starts(with: $0.0) }) {
                tokens.replaceSubrange(i..<(i + from.count), with: to)
                i += to.count
            } else {
                i += 1
            }
        }
        return tokens.joined(separator: " ")
    }
}

/// The words of a list of phrases, and the pairs of words next to each other in one ("full screen", "lock screen"):
/// what `CommandCanonical.compounds` joins and splits to.
public struct PhraseVocabulary: Sendable {
    public let words: Set<String>
    let pairs: Set<[String]>

    public init(_ phrases: some Sequence<String>) {
        var words: Set<String> = [], pairs: Set<[String]> = []
        for phrase in phrases {
            let w = phrase.split(separator: " ").map(String.init)
            words.formUnion(w)
            for i in w.indices.dropLast() { pairs.insert([w[i], w[i + 1]]) }
        }
        self.words = words
        self.pairs = pairs
    }

    /// Both vocabularies' words and pairs.
    public func adding(_ other: PhraseVocabulary) -> PhraseVocabulary {
        PhraseVocabulary(words: words.union(other.words), pairs: pairs.union(other.pairs))
    }

    private init(words: Set<String>, pairs: Set<[String]>) {
        self.words = words
        self.pairs = pairs
    }

    /// The two words `word` runs together, when they are next to each other in some phrase ("lockscreen").
    func split(_ word: String) -> [String]? {
        guard word.count >= 4 else { return nil }
        for i in 2...(word.count - 2) {
            let pair = [String(word.prefix(i)), String(word.dropFirst(i))]
            if pairs.contains(pair) { return pair }
        }
        return nil
    }
}
