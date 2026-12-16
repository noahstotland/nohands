import Foundation

// The corrections log (NH-267, plan P4): when the user puts right what NoHands heard, the pair (heard, then meant) is
// kept on this Mac as a regression set for the grammar and the recognizer. Opt-in (`correctionLog`), text only, never
// sent anywhere: `CorrectionLogPrivacyTests` fails if any file outside its allowlist names these types.

/// One correction: the words NoHands heard and acted on (or failed to), then the words the user meant.
public struct Correction: Codable, Equatable, Sendable {
    public enum How: String, Codable, Sendable {
        /// The command failed, was ignored or was stopped, and a similar one that worked followed it.
        case repeated
        /// The user said "no, I meant …" or "I said …".
        case saidMeant = "said meant"
    }

    public let date: Date
    public let heard: String
    public let meant: String
    public let how: How

    public init(date: Date, heard: String, meant: String, how: How) {
        self.date = date; self.heard = heard; self.meant = meant; self.how = how
    }

    /// Seconds from the end of a command to the start of the next for the next one to correct it.
    public static let window: TimeInterval = 10
    /// The words that start a spoken correction; what follows them is what was meant.
    static let leads: [[String]] = [["no", "i", "meant"], ["no", "i", "mean"], ["no", "i", "said"], ["i", "meant"],
                                    ["i", "mean"], ["i", "said"]]

    /// The correction `next` makes to `previous`, if any. A spoken lead ("no, I meant close tab") counts whatever
    /// happened next. Otherwise `previous` must have failed, been ignored or stopped, `next` must have worked, and
    /// their words must differ but sound alike (letters within 40% of each other, so "close tap" then "close tab", not
    /// "open mail" then "open safari"). Either way `next` starts within `window` of the end of `previous`.
    public static func detect(previous: CommandLogEntry?, next: CommandLogEntry) -> Correction? {
        // Typed text is not speech: it is never a misheard phrase, nor the correction of one (plan U1).
        guard let previous, previous.typed != true, next.typed != true else { return nil }
        let end = previous.date.addingTimeInterval(Double(previous.durationMs) / 1000)
        let gap = next.date.timeIntervalSince(end)
        guard gap >= -1, gap <= window else { return nil }   // a second of overlap: a task's end time is its own clock
        let heard = SpeechScore.words(previous.phrase)
        guard !heard.isEmpty else { return nil }
        let said = SpeechScore.words(next.phrase)
        if let lead = leads.first(where: { said.count > $0.count && said.starts(with: $0) }) {
            let meant = Array(said.dropFirst(lead.count))
            return meant == heard ? nil : Correction(date: next.date, heard: previous.phrase,
                                                     meant: meant.joined(separator: " "), how: .saidMeant)
        }
        switch previous.outcome {
        case .failed, .ignored, .stopped: break
        case .done: return nil
        }
        guard next.outcome == .done, said != heard, soundAlike(heard, said) else { return nil }
        return Correction(date: next.date, heard: previous.phrase, meant: next.phrase, how: .repeated)
    }

    /// Letter edit distance at most 40% of the longer phrase's letters.
    static func soundAlike(_ a: [String], _ b: [String]) -> Bool {
        let x = Array(a.joined()), y = Array(b.joined())
        guard !x.isEmpty, !y.isEmpty else { return false }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...y.count {
                let above = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, diagonal + (x[i - 1] == y[j - 1] ? 0 : 1))
                diagonal = above
            }
        }
        return Double(row[y.count]) <= 0.4 * Double(max(x.count, y.count))
    }
}

/// The newest 500 corrections, newest first, as stored in `~/.config/nohands/corrections.json`.
public struct CorrectionLog: Equatable, Sendable {
    public static let limit = 500

    public private(set) var entries: [Correction]

    public init(entries: [Correction] = []) { self.entries = Array(entries.prefix(Self.limit)) }

    public mutating func append(_ c: Correction) {
        entries.insert(c, at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }

    private struct File: Codable { let corrections: [Correction] }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(File(corrections: entries))
    }

    /// Anything wrong with the file gives an empty log, as `CommandLog.decode`.
    public static func decode(_ data: Data?) -> CorrectionLog {
        guard let data, !data.isEmpty else { return CorrectionLog() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode(File.self, from: data)).map { CorrectionLog(entries: $0.corrections) } ?? CorrectionLog()
    }
}

/// The corrections as a text regression set (`nohands-cli corrections`): what the heard words do today against what
/// the meant words do, through the vocabulary and the grammar, with no audio and no model.
public enum CorrectionReplay {
    public enum Verdict: String, Codable, Sendable, CaseIterable {
        /// The heard words now do what the meant words do (a vocabulary entry or a grammar phrase fixed it).
        case fixed
        /// The heard words still do something else.
        case misread
        /// The meant words go to the model, so text alone cannot judge it.
        case model
    }

    public static func verdict(_ c: Correction, grammar: CommandGrammar, vocabulary: Vocabulary = Vocabulary(),
                               macros: Macros = Macros()) -> Verdict {
        let meant = SpeechBench.outcomes([c.meant], grammar: grammar, macros: macros)
        guard meant != [.model] else { return .model }
        let heard = SpeechBench.outcomes([vocabulary.rewrite(c.heard, attention: .off)], grammar: grammar, macros: macros)
        return heard.count == meant.count && zip(heard, meant).allSatisfy(SpeechBench.same) ? .fixed : .misread
    }
}
