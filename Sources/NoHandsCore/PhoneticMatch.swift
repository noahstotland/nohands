import Foundation

/// A small Metaphone-style sound key for short spoken commands. Sounds a recognizer confuses share a code: voicing and
/// place pairs (p/b, t/d, k/g, f/v, s/z, m/n), the spellings of one sound (ph and f, ck and k, soft c and s), and silent
/// letters and vowels drop. A phrase's key is its word keys with no separator, so "scrolled own" and "scroll down" agree.
public enum PhoneticKey {
    public static func key(_ phrase: String) -> String {
        phrase.split(separator: " ").map { word(String($0)) }.joined()
    }

    /// The phrase's key with, per code, whether adding or dropping it is a weak edit: a word's leading-vowel marker
    /// `A` (all a dropped or added `h` changes: "hall" is `L`, "all" is `AL`) and a word's closing stop (`P`, `T`, `K`),
    /// which is often not released ("tab", "cut", "left").
    static func weakKey(_ phrase: String) -> (key: [UInt8], weak: [Bool]) {
        var key: [UInt8] = [], weak: [Bool] = []
        for w in phrase.split(separator: " ") {
            let codes = Array(word(String(w)).utf8)
            for (i, c) in codes.enumerated() {
                key.append(c)
                weak.append((i == 0 && c == UInt8(ascii: "A")) || (i == codes.count - 1 && Array("PTK".utf8).contains(c)))
            }
        }
        return (key, weak)
    }

    /// A person's name word's keys: its plain key, and the key read with the spellings names use for other sounds
    /// (`nameSpelling`), when that differs. Two names sound alike when their sets share a key: "Siobhan" is
    /// {`SPN`, `XFN`} and "Shivon" {`XFN`}. A set, because a name's spelling does not fix its sound ("Sienna", "Abhishek").
    public static func nameKeys(_ word: String) -> Set<String> {
        let plain = Self.word(word)
        return [plain, Self.word(nameSpelling(word))]
    }

    /// The name word respelled as it sounds under the rules English spelling misses: an opening `s` with `i` or `e`
    /// before another vowel is `sh` (Sean, Siobhan, Seamus), an opening `c` with `i` before another vowel is `k` (Irish
    /// Ciara, Cian), Irish `bh` and `mh` are `v` (Siobhan, Niamh), `ch` is `k` (Christine, Chloe, Michael), an opening
    /// `x` is `z` (Xavier), `dg` before e, i or y is `j` (Bridget), and a French closing `aux`, `eaux`, `eau` or `ault`
    /// is `o` (Margaux, Thibault).
    static func nameSpelling(_ word: String) -> String {
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        var s = Array(word.lowercased().filter { $0.isASCII && $0.isLetter })
        if s.count > 2, s[0] == "s", s[1] == "i" || s[1] == "e", vowels.contains(s[2]) { s.replaceSubrange(0...1, with: ["s", "h"]) }
        if s.count > 2, s[0] == "c", s[1] == "i", vowels.contains(s[2]) { s[0] = "k" }
        if s.first == "x" { s[0] = "z" }
        for ending in ["eaux", "aux", "eau", "ault"] where s.count > ending.count + 1 && String(s).hasSuffix(ending) {
            s.removeLast(ending.count)
            s.append("o")
            break
        }
        var out: [Character] = []
        var i = 0
        while i < s.count {
            let next: Character? = i + 1 < s.count ? s[i + 1] : nil
            if (s[i] == "b" || s[i] == "m"), next == "h", !out.isEmpty { out.append("v"); i += 2; continue }
            if s[i] == "c", next == "h" { out.append("k"); i += 2; continue }
            if s[i] == "d", next == "g", i + 2 < s.count, "eiy".contains(s[i + 2]) { i += 1; continue }
            out.append(s[i]); i += 1
        }
        return String(out)
    }

    static func word(_ word: String) -> String {
        var s = Array(word.lowercased().filter { $0.isASCII && $0.isLetter })
        guard !s.isEmpty else { return "" }
        if s.count > 1, ["kn", "gn", "pn", "wr"].contains(String(s[0...1])) { s.removeFirst() }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        let soft: Set<Character> = ["e", "i", "y"]
        var out: [Character] = []
        func emit(_ c: Character) { if out.last != c { out.append(c) } }
        if vowels.contains(s[0]) { out.append("A") }
        var i = 0
        while i < s.count {
            let c = s[i]
            let next: Character? = i + 1 < s.count ? s[i + 1] : nil
            switch c {
            case "p": if next == "h" { emit("F"); i += 1 } else { emit("P") }
            case "b": emit("P")
            case "t":
                if next == "h" { emit("T"); i += 1 }
                else if next == "c", i + 2 < s.count, s[i + 2] == "h" { emit("X"); i += 2 }
                else { emit("T") }
            case "d": emit("T")
            case "s", "z": if next == "h" { emit("X"); i += 1 } else { emit("S") }
            case "c":
                if next == "h" { emit("X"); i += 1 }
                else if next == "k" { emit("K"); i += 1 }
                else if let n = next, soft.contains(n) { emit("S") }
                else { emit("K") }
            case "g":
                if next == "h" { i += 1 }   // "right", "high": silent
                else if let n = next, soft.contains(n) { emit("X") }
                else { emit("K") }
            case "k", "q": emit("K")
            case "j": emit("X")
            case "x": emit("K"); emit("S")
            case "f", "v": emit("F")
            case "m", "n": emit("N")
            case "l": emit("L")
            case "r": emit("R")
            default: break   // vowels, h, w, y
            }
            i += 1
        }
        return String(out)
    }
}

/// Edit distance (insert, delete, substitute, a swap of neighbours) over bytes.
enum EditDistance {
    /// Edit distance in half edits: adding or dropping a position costs its cost in `cx` or `cy` (1 for a weak
    /// position, 2 for any other), a change or a swap of neighbours costs 2.
    static func weighted(_ x: [UInt8], _ cx: [UInt8], _ y: [UInt8], _ cy: [UInt8]) -> Int {
        let width = y.count + 1
        return x.withUnsafeBufferPointer { x in y.withUnsafeBufferPointer { y in
            cx.withUnsafeBufferPointer { cx in cy.withUnsafeBufferPointer { cy in
                // Three rows (two back for a swap) in one scratch buffer: no allocation per call.
                withUnsafeTemporaryAllocation(of: Int.self, capacity: 3 * width) { rows in
                    var prev2 = 0, prev = width, cur = 2 * width
                    rows[prev] = 0
                    rows[prev2] = 0
                    var j = 1
                    while j < width { rows[prev + j] = rows[prev + j - 1] + Int(cy[j - 1]); rows[prev2 + j] = 0; j += 1 }
                    var i = 1
                    while i <= x.count {
                        let xi = x[i - 1], dx = Int(cx[i - 1])
                        rows[cur] = rows[prev] + dx
                        j = 1
                        while j < width {
                            let yj = y[j - 1]
                            var d = rows[prev + j - 1] + (xi == yj ? 0 : 2)
                            let del = rows[prev + j] + dx, ins = rows[cur + j - 1] + Int(cy[j - 1])
                            if del < d { d = del }
                            if ins < d { d = ins }
                            if i > 1, j > 1, xi == y[j - 2], x[i - 2] == yj, rows[prev2 + j - 2] + 2 < d { d = rows[prev2 + j - 2] + 2 }
                            rows[cur + j] = d
                            j += 1
                        }
                        (prev2, prev, cur) = (prev, cur, prev2)
                        i += 1
                    }
                    return rows[prev + y.count]
                }
            } }
        } }
    }

    /// 0 or 1 when the plain distance is at most one, else nil: one straight pass, for the scan over every candidate.
    static func withinOne(_ x: [UInt8], _ y: [UInt8]) -> Int? {
        if x.count == y.count {
            var first = -1
            for i in 0..<x.count where x[i] != y[i] {
                if first < 0 { first = i; continue }
                // A second mismatch: only a swap of the two neighbours stays within one.
                guard i == first + 1, x[first] == y[i], x[i] == y[first], x[(i + 1)...] == y[(i + 1)...] else { return nil }
                return 1
            }
            return first < 0 ? 0 : 1
        }
        let (long, short) = x.count > y.count ? (x, y) : (y, x)
        guard long.count == short.count + 1 else { return nil }
        var i = 0
        while i < short.count, long[i] == short[i] { i += 1 }
        return long[(i + 1)...].elementsEqual(short[i...]) ? 1 : nil
    }
}

/// Picks the one candidate phrase a heard phrase is a near miss of, or nothing. Close means: the sound keys differ by at
/// most one edit and the letters by a little for their length (or the keys agree and the letters are a homophone's
/// spelling), the word counts by at most one, and the phrase has 4 letters or more. For commands, adding or dropping
/// a word's leading h or its closing stop is a weak edit and costs half. The best close candidate wins only when every
/// close candidate with a different payload scores at least `margin` worse (two phrases that do the same thing,
/// "reload" and "refresh", are not rivals). The hit carries both scores (in half edits), so a caller with several
/// recognizer alternatives (or a confidence) can weigh them.
public enum NearMatch {
    /// A phrase with its comparison forms worked out once (a class, so scanning candidates copies one reference).
    public final class Phrase: Sendable {
        public let text: String
        let letters: [UInt8]
        let key: [UInt8]
        /// Per letter and per key code, in half edits, what adding or dropping it costs: 1 when it is weak, else 2;
        /// and the letters with every position at 2, for names.
        let letterCost: [UInt8]
        let keyCost: [UInt8]
        let plainLetterCost: [UInt8]
        /// How many key codes are weak.
        let weakKeyCount: Int
        let words: Int
        let letterCount: Int
        let keyCount: Int
        public init(_ text: String) {
            self.text = text
            var letters: [UInt8] = [], weak: [Bool] = []
            let vowels = Array("aeiou".utf8), stops = Array("pbtdkgc".utf8)
            for w in text.split(separator: " ") {
                let bytes = Array(w.utf8)
                for (i, b) in bytes.enumerated() {
                    letters.append(b)
                    // A word's leading h before a vowel ("hall" / "all"), and its closing stop ("tab", "cut", "left").
                    let leadingH = i == 0 && b == UInt8(ascii: "h") && bytes.count > 1 && vowels.contains(bytes[1])
                    weak.append(leadingH || (i == bytes.count - 1 && bytes.count > 1 && stops.contains(b)))
                }
            }
            self.letters = letters
            letterCost = weak.map { $0 ? 1 : 2 }
            let (key, weakKey) = PhoneticKey.weakKey(text)
            self.key = key
            keyCost = weakKey.map { $0 ? 1 : 2 }
            plainLetterCost = [UInt8](repeating: 2, count: letters.count)
            weakKeyCount = weakKey.filter { $0 }.count
            words = text.split(separator: " ").count
            letterCount = letters.count
            keyCount = key.count
        }
    }

    public struct Candidate<Payload> {
        public let phrase: Phrase
        public let payload: Payload
        public init(phrase: String, payload: Payload) {
            self.phrase = Phrase(phrase)
            self.payload = payload
        }
    }

    public struct Hit<Payload> {
        public let candidate: Candidate<Payload>
        public let score: Int
        /// The best rival's score; nil when no rival was close.
        public let runnerUp: Int?
    }

    /// How strict: commands allow more letter edits on long phrases; on-screen names allow one up to 8 letters.
    public enum Strictness: Sendable { case command, name }

    static let minimumLetters = 4
    /// In half edits, like every score: a rival must score at least one plain edit worse.
    static let margin = 4

    static func maxLetterEdits(_ count: Int, _ strictness: Strictness) -> Int {
        switch strictness {
        case .command: return count <= 6 ? 1 : count <= 11 ? 2 : 3
        case .name: return count <= 8 ? 1 : 2
        }
    }

    /// 30% of the letters, rounded up: how far a homophone's spelling may be.
    static func homophoneEdits(_ count: Int) -> Int { (count * 3 + 9) / 10 }

    /// The key and letter distances in half edits. A command counts weak edits (a word's leading h, its closing stop)
    /// as half; an on-screen name counts every edit in full.
    private static func distances(_ heard: Phrase, _ phrase: Phrase, _ strictness: Strictness) -> (p: Int, e: Int)? {
        let weak = strictness == .command
        let p: Int
        switch EditDistance.withinOne(heard.key, phrase.key) {
        case 0?: p = 0
        case 1?: p = weak ? EditDistance.weighted(heard.key, heard.keyCost, phrase.key, phrase.keyCost) : 2
        default:
            // Two plain edits or more: close only as two weak additions or drops, which needs that many weak codes.
            let diff = heard.keyCount - phrase.keyCount
            guard weak, diff == 0 ? heard.weakKeyCount > 0 && phrase.weakKeyCount > 0
                    : diff == 2 ? heard.weakKeyCount > 1 : diff == -2 ? phrase.weakKeyCount > 1 : false else { return nil }
            p = EditDistance.weighted(heard.key, heard.keyCost, phrase.key, phrase.keyCost)
        }
        guard p <= 2 else { return nil }
        let e = weak ? EditDistance.weighted(heard.letters, heard.letterCost, phrase.letters, phrase.letterCost)
            : EditDistance.weighted(heard.letters, heard.plainLetterCost, phrase.letters, phrase.plainLetterCost)
        return (p, e)
    }

    /// The score in half edits (3 × key distance + letter distance) when `heard` is close to `phrase`, else nil. Both
    /// are lowercase words. A plain edit costs 2 and a weak one (a word's leading h, its closing stop) 1, so every
    /// bound is twice the number of plain edits it allows.
    static func score(_ heard: Phrase, _ phrase: Phrase, _ strictness: Strictness) -> Int? {
        let a = heard.letterCount, b = phrase.letterCount
        guard b >= minimumLetters, a >= minimumLetters - 1, abs(heard.words - phrase.words) <= 1,
              abs(heard.keyCount - phrase.keyCount) <= 2 else { return nil }
        let maxEdits = max(maxLetterEdits(b, strictness), homophoneEdits(b))
        guard abs(a - b) <= 2 * maxEdits else { return nil }
        // Every close pair has keys at most one plain edit apart: the short keys first, the letters only then.
        guard let (p, e) = distances(heard, phrase, strictness), e <= 2 * maxEdits else { return nil }
        // A homophone's spelling ("rite click"): the same sounds, the same words, about the same length.
        let homophone = p == 0 && e <= 2 * homophoneEdits(b) && abs(a - b) <= 1 && heard.words == phrase.words
        let close = homophone || e <= 2 * maxLetterEdits(b, strictness)
        return close ? 3 * p + e : nil
    }

    /// Whether `heard` sounds like `phrase` under the strict rule for stop words: the same sound key (not even a weak
    /// key edit), the same number of words, both 4 letters or more and at most one apart, and the letters a homophone's
    /// spelling apart (weak edits counting half). Stricter than `score`, which allows a key edit.
    static func soundsLike(_ heard: Phrase, _ phrase: Phrase) -> Bool {
        let a = heard.letterCount, b = phrase.letterCount
        guard a >= minimumLetters, b >= minimumLetters, abs(a - b) <= 1, heard.words == phrase.words,
              heard.key == phrase.key else { return false }
        return EditDistance.weighted(heard.letters, heard.letterCost, phrase.letters, phrase.letterCost) <= 2 * homophoneEdits(b)
    }

    /// Every close candidate with its score.
    static func close<Payload>(_ heard: String, _ candidates: [Candidate<Payload>], _ strictness: Strictness) -> [(Candidate<Payload>, Int)] {
        let h = Phrase(heard)
        var out: [(Candidate<Payload>, Int)] = []
        for i in candidates.indices {
            if let s = score(h, candidates[i].phrase, strictness) { out.append((candidates[i], s)) }
        }
        return out
    }

    public static func best<Payload: Equatable>(heard: String, among candidates: [Candidate<Payload>],
                                                strictness: Strictness = .command) -> Hit<Payload>? {
        pick(close(heard, candidates, strictness))
    }

    /// The winner among scored candidates, by the margin rule.
    static func pick<Payload: Equatable>(_ scored: [(Candidate<Payload>, Int)]) -> Hit<Payload>? {
        guard let top = scored.min(by: { $0.1 < $1.1 }) else { return nil }
        let rival = scored.filter { $0.0.payload != top.0.payload }.map(\.1).min()
        if let rival, rival - top.1 < margin { return nil }
        return Hit(candidate: top.0, score: top.1, runnerUp: rival)
    }
}

extension NearMatch.Candidate: Sendable where Payload: Sendable {}
extension NearMatch.Hit: Sendable where Payload: Sendable {}
