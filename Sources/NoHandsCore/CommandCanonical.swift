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

    /// The word lowercased with surrounding punctuation trimmed, for comparing against the word lists.
    private static func bare(_ word: Substring) -> String {
        word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:\"'"))
    }

    /// Drops hesitations ("uh", "um"), a leading run of politeness and openers ("okay", "please", "so"), and a closing
    /// "please", "thanks" or "thank you". After a lead that takes the user's own words (`type`, `spell`, `select`,
    /// `delete`, `replace`, `go before`, `find`, …) nothing is dropped. The transcript is kept when nothing would be left.
    public static func tidy(_ transcript: String) -> String {
        var words = transcript.split(whereSeparator: { $0.isWhitespace })[...]
        while let first = words.first, hesitations.contains(bare(first)) || leadFillers.contains(bare(first)) { words = words.dropFirst() }
        if let first = words.first, verbatimLeads.contains(bare(first))
            || (bare(first) == "go" && words.dropFirst().first.map { ["before", "after"].contains(bare($0)) } == true) {
            return words.isEmpty ? transcript : words.joined(separator: " ")
        }
        var kept = words.filter { !hesitations.contains(bare($0)) }
        while let last = kept.last {
            if trailFillers.contains(bare(last)) { kept.removeLast(); continue }
            if kept.count >= 2, bare(last) == "you", bare(kept[kept.count - 2]) == "thank" { kept.removeLast(2); continue }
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
    public static func fold(_ transcript: String) -> String {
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
