import Foundation

/// What `shortcuts.run` does with a name (plan S7), decided by code from the installed shortcuts and the user's words.
public enum ShortcutPlan: Equatable, Sendable {
    /// The user's words named this installed shortcut: it runs without asking.
    case run(String)
    /// The model chose this installed shortcut but the user's words did not name it: it waits for a spoken yes.
    case confirm(String)
    /// Two or more are close: the user has to say which.
    case choose(String, [SkillCandidate])
    /// No installed shortcut matches.
    case notFound(String)
}

/// Matches shortcut names (plan S7). A Shortcut can do anything (send, delete, pay), so `shortcuts.run` is class
/// `none` only when the user named it: the model's name is matched against the installed shortcuts by spelling and
/// sound (`ContactMatch.wordScore`), and the matched shortcut runs at once only when its own name is in what the user
/// said, word by word, by spelling or by sound. A shortcut the model chose that the user did not name waits for a yes.
///
/// Ranking scores: the same words 100; the same number of words, each alike, the weakest word deciding (88 for a
/// spelling slip, 72 to 78 for the same sound, 55 for a weak sound); the model's words a run inside a longer name (or
/// the other way round) 60. It acts alone at `actAt` or more with no other within `ContactMatch.closeGap`.
public enum ShortcutMatch {
    public static let partial = 60
    /// The lowest score that picks a shortcut without asking which (as `RecipientResolution`).
    public static let actAt = 70
    /// The lowest word score that counts as the user saying a word of the name: a spelling slip or the same sound.
    public static let namedWord = ContactMatch.sound - 6

    /// Words that do not count in a name: articles, "my", and "shortcut" itself ("run my morning routine shortcut").
    static let skipped: Set<String> = ["the", "a", "an", "my", "shortcut", "shortcuts"]
    /// Disfluencies dropped from what was said ("run the uh log water shortcut").
    static let fillers: Set<String> = ["uh", "um", "er", "erm", "uhm", "hmm"]

    /// The installed shortcuts `heard` matches, best first, at most `ContactMatch.limit`. `id` and `label` are the
    /// shortcut's exact name.
    public static func rank(_ heard: String, in installed: [String]) -> [SkillCandidate] {
        let h = words(heard)
        guard !h.isEmpty else { return [] }
        var scored: [(String, Int)] = []
        for name in Set(installed) {
            let n = words(name)
            guard !n.isEmpty, let s = score(h, n) else { continue }
            scored.append((name, s))
        }
        let top = scored.map(\.1).max() ?? 0
        return scored.filter { $0.1 >= top - ContactMatch.dropGap }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
            .prefix(ContactMatch.limit)
            .map { SkillCandidate(id: $0.0, label: $0.0, score: $0.1) }
    }

    /// Whether `said` holds the words of `name` in order, each by spelling or by sound (fillers between them aside).
    public static func named(_ name: String, in said: String) -> Bool {
        let n = words(name), s = words(said).filter { !fillers.contains($0) }
        guard !n.isEmpty, s.count >= n.count else { return false }
        return (0...(s.count - n.count)).contains { start in
            zip(s[start...], n).allSatisfy { (ContactMatch.wordScore($0, $1) ?? 0) >= namedWord }
        }
    }

    /// The plan for a `shortcuts.run` call naming `heard`, with `said` the user's words (nil when none reached the
    /// call: a macro, a spoken command) and `installed` the names `shortcuts list` gave.
    public static func plan(_ heard: String, said: String?, installed: [String]) -> ShortcutPlan {
        let ranked = rank(heard, in: installed)
        guard let best = ranked.first, let top = best.score else { return .notFound(notFoundLine(heard)) }
        let close = ContactMatch.close(ranked)
        guard top >= actAt, close.count == 1 else {
            let names = close.map { "“\($0.label)”" }
            let line = names.count == 1 ? "did you mean the shortcut \(names[0])?"
                : "which shortcut: \(names.dropLast().joined(separator: ", ")) or \(names.last!)?"
            return .choose(line, close)
        }
        return said.map { named(best.label, in: $0) } == true ? .run(best.label) : .confirm(best.label)
    }

    public static func notFoundLine(_ heard: String) -> String {
        // Model text in a HUD line: control characters dropped, cut to 40.
        var kept = String.UnicodeScalarView()
        for u in heard.unicodeScalars where !CharacterSet.controlCharacters.contains(u) { kept.append(u) }
        let shown = String(String(kept).prefix(40))
        return "no shortcut called \(shown): check its name in Shortcuts"
    }

    /// The yes line for a shortcut the user did not name.
    public static func confirmLine(_ name: String) -> String { "run the shortcut “\(name)”" }

    /// Lowercase words, accents folded, letters and digits only, `skipped` words left out (unless that leaves none).
    static func words(_ text: String) -> [String] {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        let all = folded.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) && $0 != "'" && $0 != "’" })
            .map { (w: Substring) -> String in String(w.filter { $0 != "'" && $0 != "’" }) }.filter { !$0.isEmpty }
        let kept = all.filter { !skipped.contains($0) }
        return kept.isEmpty ? all : kept
    }

    static func score(_ h: [String], _ n: [String]) -> Int? {
        if h == n { return ContactMatch.exact }
        if h.count == n.count {
            var worst = ContactMatch.exact
            for (a, b) in zip(h, n) {
                guard let s = ContactMatch.wordScore(a, b) else { return nil }
                worst = min(worst, s)
            }
            return worst
        }
        let (short, long) = h.count < n.count ? (h, n) : (n, h)
        let run = (0...(long.count - short.count)).contains { start in
            zip(long[start...], short).allSatisfy { (ContactMatch.wordScore($0, $1) ?? 0) >= namedWord }
        }
        return run ? partial : nil
    }
}
