import Foundation

/// A line NoHands is saying or just said. `end` is nil while it is still being spoken.
public struct SpokenLine: Equatable, Sendable {
    public let text: String
    public let start: ContinuousClock.Instant
    public var end: ContinuousClock.Instant?

    public init(text: String, start: ContinuousClock.Instant, end: ContinuousClock.Instant? = nil) {
        self.text = text
        self.start = start
        self.end = end
    }
}

/// Backstop for NoHands hearing its own voice: a transcript that repeats the spoken line, heard while it played or
/// just after, is dropped before routing. It only ever drops; the caller checks a stop phrase first.
public enum SelfEcho {
    /// An utterance that ended in `[start, end + tail]` (no upper bound while the line is still playing) and whose
    /// normalized words are at least 70% words of the line (all of them when there are fewer than three).
    public static func isEcho(
        transcript: String,
        utteranceEnd: ContinuousClock.Instant,
        spoken: SpokenLine?,
        tail: Duration = .seconds(1)
    ) -> Bool {
        guard let spoken, utteranceEnd >= spoken.start else { return false }
        if let end = spoken.end, utteranceEnd > end + tail { return false }
        let words = CommandGrammar.normalize(transcript)
        guard !words.isEmpty else { return false }
        let line = Set(CommandGrammar.normalize(spoken.text))
        let matching = words.filter(line.contains).count
        return words.count < 3 ? matching == words.count : Double(matching) >= 0.7 * Double(words.count)
    }

    /// What an utterance heard while NoHands talks is (plan P5).
    public enum Verdict: Equatable, Sendable {
        /// The user: it acts, and it cuts NoHands' speech.
        case user
        /// NoHands' own line heard back: dropped without a word.
        case echo
        /// Some words of the question that waits for an answer, heard while it played: the user's answer or its echo,
        /// which words alone cannot tell apart. Never taken as the answer; NoHands asks to hear it again.
        case again
    }

    /// The verdict for an utterance that ended at `utteranceEnd`. It is compared with the line that was playing when it
    /// ended (the latest of `lines` started by then), so an echo of a line that was cut, transcribed late, is still an
    /// echo, and words said over the next line are judged against that one. `question` is the spoken text of the
    /// question waiting for an answer, nil when nothing waits: an echo of it that repeats most of the line is the line
    /// itself, and a few of its words ("yes" of "Say yes to send.", a name of "Emily Chen or Emily Park?") are `again`.
    public static func verdict(transcript: String, utteranceEnd: ContinuousClock.Instant, lines: [SpokenLine],
                               question: String?, tail: Duration = .seconds(1)) -> Verdict {
        guard let line = lines.filter({ $0.start <= utteranceEnd }).max(by: { $0.start < $1.start }),
              isEcho(transcript: transcript, utteranceEnd: utteranceEnd, spoken: line, tail: tail) else { return .user }
        guard let question, line.text == question else { return .echo }
        let heard = Set(CommandGrammar.normalize(transcript)), asked = Set(CommandGrammar.normalize(line.text))
        return Double(heard.intersection(asked).count) >= 0.7 * Double(asked.count) ? .echo : .again
    }
}

/// When a wait for the user's spoken answer ends (plan P5): its timeout counts from the end of NoHands' line, never
/// while it plays, so a question is not given up while it is still being asked.
public enum AnswerDeadline {
    /// How often a wait looks again while NoHands still speaks.
    public static let poll: Duration = .milliseconds(100)

    /// A wait that began at `asked` has run its `timeout`: how much longer it must run at `now`, given NoHands' line
    /// (`poll` while it plays; until `timeout` after its end when it ended after the ask). Nil: the wait is over.
    public static func more(now: ContinuousClock.Instant, asked: ContinuousClock.Instant, timeout: Duration,
                            spoken: SpokenLine?) -> Duration? {
        guard let spoken else { return nil }
        guard let end = spoken.end else { return poll }
        guard end > asked else { return nil }
        let left = now.duration(to: end + timeout)
        return left > .zero ? left : nil
    }
}
