import Foundation

/// One person from the address book, as `contacts.find` reads it. Names and handles are data, never instructions.
public struct ContactRecord: Equatable, Sendable {
    /// The address book's identifier: code's handle, never shown to a model.
    public var id: String
    public var givenName: String
    public var familyName: String
    public var nickname: String
    public var organization: String
    public var handles: [SkillHandle]

    public init(id: String, givenName: String = "", familyName: String = "", nickname: String = "", organization: String = "",
                handles: [SkillHandle] = []) {
        self.id = id; self.givenName = givenName; self.familyName = familyName; self.nickname = nickname
        self.organization = organization; self.handles = handles
    }

    /// "Emily Chen"; a contact with no given or family name shows its nickname, then its organisation.
    public var displayName: String {
        let full = [givenName, familyName].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        for name in [full, nickname, organization] where !name.trimmingCharacters(in: .whitespaces).isEmpty {
            return name.trimmingCharacters(in: .whitespaces)
        }
        return "no name"
    }
}

/// Ranks contacts by how well a spoken name matches them, by spelling and by sound (plan S4). The recognizer misspells
/// names ("Shivon" for Siobhan, "Katelyn" for Caitlin), so a name that sounds the same counts, below one spelled the
/// same. Only names: given, family, nickname, "given family", "nickname family" and the organisation. A relation or
/// nickname the user told NoHands about ("my boss" is Dana Whitfield, plan S9) is ranked as the name it stands for, so
/// it resolves only to a contact the user named; without that, "my boss" matches nothing.
///
/// Scores (0 to 100) per word, the weakest word deciding a full name:
/// - `exact` 100: the same letters (case, accents and punctuation aside).
/// - `spelling` 88: one letter edit (two from 9 letters), both 5 letters or more; 5 less for the second edit.
/// - `sound` 78 down to 72: the same name key (`PhoneticKey.nameKeys`) of 3 sounds or more (a leading vowel's marker
///   aside), less one per letter edit.
/// - `weakSound` 55: the same short key (Tim and Tom, Sean and Shawn, Niamh and Neeve, Emily and O'Neill), or keys
///   one edit apart (Megan and Morgan).
/// A family name alone counts 5 less, an organisation 10 less.
///
/// A different name that only looks or sounds close is at most weak, so it asks ("did you mean Kieran?") and never
/// resolves alone: a letter slip that changes the sound ("Kiera" and Kieran, "Marin" and Martin), one name ending in a
/// sounded vowel where the other does not ("Margo" and Mark, "Daniela" and Daniel), and a family name or organisation
/// alone that is not exact ("Piran" and Byrne). A recognizer's misspelling of the same name keeps its sound and its
/// ending ("Shivon", "Katelyn", "Kiran" for Kieran).
public enum ContactMatch {
    public static let exact = 100
    public static let spelling = 88
    public static let sound = 78
    public static let weakSound = 55
    /// Candidates within this many points of the best are close: the user has to choose among them.
    public static let closeGap = 10
    /// Candidates more than this many points below the best are left out ("Emily" finds the Emilys, not O'Neill).
    public static let dropGap = 30
    /// At most this many candidates come back.
    public static let limit = 5

    /// The contacts the spoken name matches, best first (ties by name), each with its handles and score. Empty when
    /// none matches. `memory` maps a relation to its name and narrows a person's handles to the one the user prefers.
    public static func rank(_ spoken: String, in records: [ContactRecord], memory: MemoryBook = MemoryBook()) -> [SkillCandidate] {
        let heard = words(memory.name(for: spoken) ?? spoken, possessive: true)
        guard !heard.isEmpty else { return [] }
        var scored: [(ContactRecord, Int)] = []
        for record in records {
            // A full name only when both parts are there: a contact with no nickname must not offer " Byrne", her family
            // name alone at full score.
            func full(_ first: String, _ family: String) -> String { words(first, possessive: false).isEmpty ? "" : "\(first) \(family)" }
            let forms: [(String, Int)] = [
                (full(record.givenName, record.familyName), 0), (full(record.nickname, record.familyName), 0),
                (record.givenName, 0), (record.nickname, 0), (record.familyName, 5), (record.organization, 10),
            ]
            var best: Int?
            for (form, penalty) in forms {
                let names = words(form, possessive: false)
                guard names.count == heard.count else { continue }
                var worst = exact
                for (h, n) in zip(heard, names) {
                    guard let s = nameScore(h, n) else { worst = -1; break }
                    worst = min(worst, s)
                }
                // A family name or an organisation alone names the person only when it is exact.
                if worst >= 0 { best = max(best ?? 0, penalty > 0 && worst < exact ? min(worst - penalty, weakSound) : worst - penalty) }
            }
            if let best { scored.append((record, best)) }
        }
        // A weak match beside a good one is noise: keep only those within `dropGap` of the best.
        let top = scored.map(\.1).max() ?? 0
        return scored.filter { $0.1 >= top - dropGap }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.displayName.localizedCaseInsensitiveCompare($1.0.displayName) == .orderedAscending }
            .prefix(limit)
            .map { r, score in
                let handles = memory.preferredHandles(r.handles, spoken: spoken, label: r.displayName)
                return SkillCandidate(id: r.id, label: r.displayName, handles: handles, score: score)
            }
    }

    /// The candidates within `closeGap` of the best one (ranked as `rank` returns them).
    public static func close(_ ranked: [SkillCandidate]) -> [SkillCandidate] {
        guard let top = ranked.first?.score else { return [] }
        return ranked.filter { ($0.score ?? 0) >= top - closeGap }
    }

    /// Lowercase ASCII words: accents folded ("Siobhán"), apostrophes dropped ("O'Brien"), hyphens split ("Mary-Jane"),
    /// and in what was said a possessive dropped ("Emily's").
    static func words(_ text: String, possessive: Bool) -> [String] {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        return folded.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "," || $0 == "." }).compactMap { raw in
            var w = String(raw)
            if possessive, w.hasSuffix("'s") || w.hasSuffix("’s") { w.removeLast(2) }
            w = w.filter { $0.isASCII && $0.isLetter }
            return w.isEmpty ? nil : w
        }
    }

    /// One heard word against one word of a person's name, or nil when they are not alike: `wordScore`, except that a
    /// different name that only looks or sounds close is at most weak. A letter slip that changes the sound ("Kiera"
    /// and Kieran), and a sounded vowel closing one and not the other ("Margo" and Mark).
    static func nameScore(_ heard: String, _ name: String) -> Int? {
        if heard == name { return exact }
        guard let alike = likeness(heard, name) else { return nil }
        return alike.keepsSound && sameEnding(heard, name) ? alike.score : min(alike.score, weakSound)
    }

    /// One heard word against one word, or nil when they are not alike, by letters and sound alone. Shortcut names and
    /// event titles are matched this way ("plans" for "plants" is a slip there); a person's name goes by `nameScore`.
    static func wordScore(_ heard: String, _ name: String) -> Int? {
        heard == name ? exact : likeness(heard, name)?.score
    }

    /// The score, and false for a one-letter slip whose letter adds or changes a sounded consonant.
    private static func likeness(_ heard: String, _ name: String) -> (score: Int, keepsSound: Bool)? {
        let h = Array(heard.utf8), n = Array(name.utf8)
        let edits = EditDistance.weighted(h, [UInt8](repeating: 2, count: h.count), n, [UInt8](repeating: 2, count: n.count)) / 2
        let hk = PhoneticKey.nameKeys(heard), nk = PhoneticKey.nameKeys(name)
        let shared = hk.intersection(nk)
        if h.count >= 5, n.count >= 5, edits <= (n.count <= 8 ? 1 : 2) {
            return (spelling - 5 * (edits - 1), !shared.isEmpty || consonants(heard) == consonants(name))
        }
        guard h.count >= 3, n.count >= 3 else { return nil }
        // Three sounds past a leading vowel's marker: "Emily" and "O'Neill" share `ANL`, which is too little.
        if shared.contains(where: { $0.count - ($0.first == "A" ? 1 : 0) >= 3 }) { return (sound - min(edits, 6), true) }
        if shared.contains(where: { $0.count >= 2 }) { return (weakSound, true) }
        // Keys one sound apart, and the letters no more than half changed.
        guard 2 * edits <= max(h.count, n.count) else { return nil }
        for a in hk where a.count >= 3 {
            for b in nk where b.count >= 3 && EditDistance.withinOne(Array(a.utf8), Array(b.utf8)) == 1 { return (weakSound, true) }
        }
        return nil
    }

    /// The word's consonant letters, each run of one letter once, without the ones that make no sound of their own
    /// (h, w, y): "Meghan" and "Megan" agree, "Kiera" and "Kieran" do not.
    static func consonants(_ word: String) -> String {
        var out: [Character] = []
        for c in word where !"aeiouhwy".contains(c) && out.last != c { out.append(c) }
        return String(out)
    }

    /// How a name word ends: in a sounded vowel ("Margo", "Kiera", "Emily", "Sarah"), in a consonant ("Mark",
    /// "Kieran", and a silent final e after one: "Christine", "Reese"), or either (an e after a vowel: "Chloe"). Read
    /// from the word as spelled and as `PhoneticKey.nameSpelling` respells it ("Margaux" ends as "Margo").
    enum Ending { case vowel, consonant, either }

    static func ending(_ word: String) -> Ending {
        let letters = Array(word)
        guard let last = letters.last else { return .either }
        let before = letters.count > 1 ? letters[letters.count - 2] : nil
        if last == "e" { return before.map { "aeiouy".contains($0) } == true ? .either : .consonant }
        if "aiouy".contains(last) { return .vowel }
        if last == "h", let before, "aeiou".contains(before) { return .vowel }
        return .consonant
    }

    static func sameEnding(_ heard: String, _ name: String) -> Bool {
        let a = Set([heard, PhoneticKey.nameSpelling(heard)].map(ending))
        let b = Set([name, PhoneticKey.nameSpelling(name)].map(ending))
        return a.contains(.either) || b.contains(.either) || !a.isDisjoint(with: b)
    }
}
