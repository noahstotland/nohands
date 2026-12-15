import Foundation

/// A small Metaphone-style sound key for short spoken commands. Sounds a recognizer confuses share a code: voicing and
/// place pairs (p/b, t/d, k/g, f/v, s/z, m/n), the spellings of one sound (ph and f, ck and k, soft c and s), and silent
/// letters and vowels drop. A phrase's key is its word keys with no separator, so "scrolled own" and "scroll down" agree.
public enum PhoneticKey {
    public static func key(_ phrase: String) -> String {
        phrase.split(separator: " ").map { word(String($0)) }.joined()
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

/// Edit distance (insert, delete, substitute; a swap of neighbours counts once) over bytes.
enum EditDistance {
    /// 0 or 1 when the distance is at most one, else nil: one straight pass, for the scan over every candidate.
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

    static func between(_ x: [UInt8], _ y: [UInt8]) -> Int {
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        let width = y.count + 1
        // Three rows (two back for a swap) in one scratch buffer: no allocation per call.
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: 3 * width) { rows in
            var (prev2, prev, cur) = (0, width, 2 * width)
            for j in 0..<width { rows[prev + j] = j; rows[prev2 + j] = 0 }
            for i in 1...x.count {
                rows[cur] = i
                for j in 1...y.count {
                    let cost = x[i - 1] == y[j - 1] ? 0 : 1
                    var d = min(rows[prev + j] + 1, rows[cur + j - 1] + 1, rows[prev + j - 1] + cost)
                    if i > 1, j > 1, x[i - 1] == y[j - 2], x[i - 2] == y[j - 1] { d = min(d, rows[prev2 + j - 2] + 1) }
                    rows[cur + j] = d
                }
                (prev2, prev, cur) = (prev, cur, prev2)
            }
            return rows[prev + y.count]
        }
    }
}

/// Picks the one candidate phrase a heard phrase is a near miss of, or nothing. Close means: the sound keys differ by at
/// most one edit and the letters by a little for their length (or the keys agree and the letters are a homophone's
/// spelling), the word counts by at most one, and the phrase has 4 letters or more. The best close candidate wins only
/// when every close candidate with a different payload scores at least `margin` worse (two phrases that do the same
/// thing, "reload" and "refresh", are not rivals). The hit carries both scores, so a caller with several recognizer
/// alternatives (or a confidence) can weigh them.
public enum NearMatch {
    /// A phrase with its comparison forms worked out once (a class, so scanning candidates copies one reference).
    public final class Phrase: Sendable {
        public let text: String
        let letters: [UInt8]
        let key: [UInt8]
        let words: Int
        let letterCount: Int
        let keyCount: Int
        public init(_ text: String) {
            self.text = text
            letters = Array(text.utf8.filter { $0 != UInt8(ascii: " ") })
            key = Array(PhoneticKey.key(text).utf8)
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
    static let margin = 2

    static func maxLetterEdits(_ count: Int, _ strictness: Strictness) -> Int {
        switch strictness {
        case .command: return count <= 6 ? 1 : count <= 11 ? 2 : 3
        case .name: return count <= 8 ? 1 : 2
        }
    }

    /// The score (3 × key edits + letter edits) when `heard` is close to `phrase`, else nil. Both are lowercase words.
    static func score(_ heard: Phrase, _ phrase: Phrase, _ strictness: Strictness) -> Int? {
        let a = heard.letterCount, b = phrase.letterCount
        guard b >= minimumLetters, a >= minimumLetters - 1, abs(heard.words - phrase.words) <= 1,
              abs(heard.keyCount - phrase.keyCount) <= 1 else { return nil }
        let homophoneEdits = (b * 3 + 9) / 10   // 30% of the letters, rounded up
        let maxEdits = max(maxLetterEdits(b, strictness), homophoneEdits)
        guard abs(a - b) <= maxEdits else { return nil }
        // Every close pair has keys at most one edit apart: check the short keys before the letters.
        guard let p = EditDistance.withinOne(heard.key, phrase.key) else { return nil }
        let e = EditDistance.between(heard.letters, phrase.letters)
        guard e <= maxEdits else { return nil }
        // A homophone's spelling ("rite click"): the same sounds, the same words, about the same length.
        let homophone = p == 0 && e <= homophoneEdits && abs(a - b) <= 1 && heard.words == phrase.words
        let close = homophone || (p <= 1 && e <= maxLetterEdits(b, strictness))
        return close ? 3 * p + e : nil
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
