import Foundation

/// What the user's own words allow (plan H1). Text a model read (a thread, a page, a file or contact name, an app's
/// name) can put a phone number, an address or a link in front of it; these checks let code tell whether the user said
/// it, so a model fooled by that text cannot pick who a message goes to, or slip a link or number into a draft that
/// counts down on its own.
public enum UserWords {
    /// Whether `recipient` (a name, a phone number or an email address, as a skill call holds it) is in `said`.
    ///
    /// - A phone number (7 or more digits): its digits, with or without a leading country code 1, appear in a row among
    ///   the digits said (digit words "five", "oh" count).
    /// - An email address: its letters and digits in order, with "@" and "." left out or said as "at" and "dot".
    /// - A name: every word of it starts a word said ("Emily" in "tell emily's sister" too, "Em B" in "em benchley"), or
    ///   sounds like a word said as `ContactMatch` resolves a name alone ("Siobhan" in "text shivon").
    public static func names(_ recipient: String, in said: String) -> Bool {
        let r = fold(recipient).trimmingCharacters(in: .whitespacesAndNewlines)
        guard r.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        if r.contains("@") { return saidAsText(r, in: said) }
        let digits = r.filter(\.isNumber)
        if digits.count >= minPhoneDigits { return saidAsDigits(digits, in: said) }
        let have = words(said)
        let heard = ContactMatch.words(said, possessive: true)
        return words(r).allSatisfy { w in
            have.contains { $0.hasPrefix(w) } || soundsSaid(w, heard)
        }
    }

    /// A name word the user said in a recognizer's spelling (plan P2): "Siobhan" for "shivon" heard, as `ContactMatch`
    /// scores it, at the score at which a contact resolves alone. A weaker likeness ("Tom" for "tim") is not the user
    /// naming them.
    static func soundsSaid(_ word: String, _ heard: [String]) -> Bool {
        guard let name = ContactMatch.words(word, possessive: false).first, word.contains(where: \.isLetter) else { return false }
        return heard.contains { (ContactMatch.wordScore($0, name) ?? 0) >= RecipientResolution.resolveAt }
    }

    /// The links, email addresses and phone numbers in `text` that `said` does not hold, in order: what a written
    /// message may not carry unless the user sees it and says "send it".
    public static func foreign(in text: String, said: String) -> [String] {
        found(in: fold(text)).filter { item in
            let digits = item.filter(\.isNumber)
            if !item.contains("@"), !item.contains(where: \.isLetter), digits.count >= minPhoneDigits {
                return !saidAsDigits(digits, in: said)
            }
            return !saidAsText(item, in: said)
        }
    }

    static let minPhoneDigits = 7

    /// Links (with a scheme, `www.`, or a bare domain with a path), email addresses and phone numbers.
    static func found(in text: String) -> [String] {
        var items: [(Range<String.Index>, String)] = []
        let ns = text as NSString
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue
                                                     | NSTextCheckingResult.CheckingType.phoneNumber.rawValue) {
            for m in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let range = Range(m.range, in: text) else { continue }
                let s = String(text[range])
                if m.resultType == .phoneNumber, s.filter(\.isNumber).count < minPhoneDigits { continue }
                items.append((range, s))
            }
        }
        // What the detector leaves: an address with a reserved or unknown top-level name ("evil.example/x"), and a
        // number written with dots.
        for pattern in [#"[^\s@<>()"']+@[^\s@<>()"']+\.[A-Za-z]{2,}"#, #"\b[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}/[^\s]*"#,
                        #"\+?\d[\d .()-]{5,}\d"#] {
            var from = text.startIndex
            while let range = text.range(of: pattern, options: .regularExpression, range: from..<text.endIndex) {
                from = range.upperBound
                let s = String(text[range])
                if pattern.hasPrefix(#"\+?"#), s.filter(\.isNumber).count < minPhoneDigits { continue }
                if !items.contains(where: { $0.0.overlaps(range) }) { items.append((range, s)) }
            }
        }
        return items.sorted { $0.0.lowerBound < $1.0.lowerBound }.map(\.1)
    }

    /// Letters and digits of an address or link, in order, against the same of the words said: "bob@evil.com" is in
    /// "bob at evil dot com" and in "bob@evil.com" ("/" may be said as "slash"). A scheme and `www.` are not needed.
    static func saidAsText(_ item: String, in said: String) -> Bool {
        var t = fold(item).lowercased()
        for prefix in ["mailto:", "https://", "http://"] where t.hasPrefix(prefix) { t.removeFirst(prefix.count) }
        if t.hasPrefix("www.") { t.removeFirst(4) }
        while let last = t.last, ".,;:!?)/".contains(last) { t.removeLast() }
        let have = alnum(said)
        let plain = alnum(t)
        let spoken = alnum(t.replacingOccurrences(of: "@", with: " at ").replacingOccurrences(of: ".", with: " dot ")
            .replacingOccurrences(of: "/", with: " slash "))
        return !plain.isEmpty && (have.contains(plain) || have.contains(spoken))
    }

    static func saidAsDigits(_ digits: String, in said: String) -> Bool {
        let have = saidDigits(said)
        if have.contains(digits) { return true }
        return digits.hasPrefix("1") && digits.count > minPhoneDigits && have.contains(digits.dropFirst())
    }

    static let digitWords: [String: Character] = ["zero": "0", "oh": "0", "o": "0", "one": "1", "two": "2", "three": "3",
                                                  "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9"]

    /// The digits of the words said, in order, digit words as digits.
    static func saidDigits(_ said: String) -> String {
        var out = ""
        for token in fold(said).lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }) {
            if let d = digitWords[String(token)] { out.append(d) } else { out += token.filter(\.isNumber) }
        }
        return out
    }

    static func fold(_ s: String) -> String { s.precomposedStringWithCompatibilityMapping }
    static func alnum(_ s: String) -> String { String(fold(s).lowercased().filter { $0.isLetter || $0.isNumber }) }
    static func words(_ s: String) -> [String] {
        fold(s).lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }
}
