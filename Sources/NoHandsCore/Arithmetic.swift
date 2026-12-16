import Foundation

/// Spoken arithmetic answered on the Mac with no model (NH-397): "what's 15 percent of 80", "what is 12 times 7".
/// Only a whole utterance that is one binary operation matches; anything else is nil and goes on as before.
public enum Arithmetic {
    public static let divideByZero = "can't divide by zero"

    enum Op: String { case plus, minus, times, dividedBy = "divided by", percentOf = "percent of" }

    private static let leads: [[String]] = [["what's"], ["whats"], ["what", "is"], ["how", "much", "is"], ["calculate"]]
    private static let ops: [([String], Op)] = [
        (["plus"], .plus), (["+"], .plus), (["minus"], .minus), (["times"], .times), (["multiplied", "by"], .times),
        (["x"], .times), (["×"], .times), (["*"], .times), (["divided", "by"], .dividedBy), (["over"], .dividedBy),
        (["/"], .dividedBy), (["÷"], .dividedBy), (["percent", "of"], .percentOf),
    ]

    /// The answer line for an arithmetic question ("15 percent of 80 is 12"), or nil when the words are anything else.
    public static func answer(_ transcript: String) -> String? {
        var words = tokens(transcript)
        if let lead = leads.first(where: { words.starts(with: $0) }) { words.removeFirst(lead.count) }
        // Exactly one operator, with a number on each side.
        var found: (at: Int, length: Int, op: Op)?
        var i = 0
        while i < words.count {
            if let (phrase, op) = ops.first(where: { words[i...].starts(with: $0.0) }) {
                guard found == nil else { return nil }
                found = (i, phrase.count, op)
                i += phrase.count
            } else {
                i += 1
            }
        }
        guard let (at, length, op) = found, let a = number(Array(words[..<at])),
              let b = number(Array(words[(at + length)...])) else { return nil }
        let result: Double
        switch op {
        case .plus: result = a + b
        case .minus: result = a - b
        case .times: result = a * b
        case .dividedBy:
            guard b != 0 else { return divideByZero }
            result = a / b
        case .percentOf: result = a * b / 100
        }
        guard result.isFinite else { return nil }
        return "\(format(a)) \(op.rawValue) \(format(b)) is \(format(result))"
    }

    /// Lowercased words; "15%" reads as "15 percent", commas in "1,000" and closing punctuation go.
    static func tokens(_ transcript: String) -> [String] {
        let text = transcript.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "%", with: " percent ").replacingOccurrences(of: ",", with: "")
            .filter { !"?!".contains($0) }
        return text.split(whereSeparator: \.isWhitespace).map { String($0) }.compactMap { word in
            var w = word
            while w.hasSuffix(".") { w.removeLast() }   // a sentence's period, not "2.5"
            return w.isEmpty ? nil : w
        }
    }

    /// Digits ("2.5", "-3") or number words ("forty two", "negative five"). Homophones such as "to" are not numbers here.
    static func number(_ words: [String]) -> Double? {
        if words.count == 1, words[0].contains(where: \.isNumber), let v = Double(words[0]) { return v }
        if words.first == "negative" { return number(Array(words.dropFirst())).map { -$0 } }
        guard !words.isEmpty, words.allSatisfy({ NumberWords.isNumeral($0) || $0 == "and" }),
              let v = NumberWords.parse(words) else { return nil }
        return Double(v)
    }

    /// No trailing ".0", at most four decimals.
    static func format(_ value: Double) -> String {
        let r = (value * 10_000).rounded() / 10_000
        if r == r.rounded(), abs(r) < 1e15 { return String(Int64(r)) }
        var s = String(format: "%.4f", r)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }
}
