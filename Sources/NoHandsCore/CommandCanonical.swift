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

    /// Word runs the recognizer writes differently from the grammar, longest first.
    private static let compounds: [([String], [String])] = [
        (["screen", "shot"], ["screenshot"]), (["back", "space"], ["backspace"]), (["spot", "light"], ["spotlight"]),
        (["left", "click"], ["click"]), (["un", "mute"], ["unmute"]), (["un", "do"], ["undo"]), (["re", "do"], ["redo"]),
        (["fullscreen"], ["full", "screen"]), (["pageup"], ["page", "up"]), (["pagedown"], ["page", "down"]),
        (["doubleclick"], ["double", "click"]), (["rightclick"], ["right", "click"]), (["lockscreen"], ["lock", "screen"]),
        (["nevermind"], ["never", "mind"]),
    ]
    private static let joiners: Set<Character> = ["-", "\u{2013}", "\u{2014}", ":"]

    /// Lowercase, diacritics folded, ASR punctuation dropped, a hyphen, dash or colon between two word characters a
    /// space ("Right-click", "Command-S", "wi-fi"), then the compound table ("fullscreen", "screen shot", "back space").
    /// After a lead that takes the user's words (`type`, `spell`, `go to`, `search`, …) only the lead is folded, so
    /// "Type: café" still types "café" and "spell kilo é" still fails.
    public static func fold(_ transcript: String) -> String {
        let raw = transcript.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let first = raw.first.map({ foldAll($0) }), let lead = first.split(separator: " ").first.map(String.init) else {
            return foldAll(transcript)
        }
        // The lead is a verbatim lead, plus "to", "for", "before" or "after" when that is the second word, or "go to",
        // "go before", "go after". Any other "go …" ("Go full-screen") is folded whole.
        let second = raw.count > 1 ? foldAll(raw[1]) : ""
        let leadWords: Int
        if verbatimLeads.contains(lead) {
            leadWords = ["to", "for", "before", "after"].contains(second) ? 2 : 1
        } else if lead == "go", ["to", "before", "after"].contains(second) {
            leadWords = 2
        } else {
            return foldAll(transcript)
        }
        return ([foldAll(raw.prefix(leadWords).joined(separator: " "))] + raw.dropFirst(leadWords)).joined(separator: " ")
    }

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
