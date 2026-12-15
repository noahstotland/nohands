import Foundation

/// What an utterance heard while a task runs does to it (NH-227). Conservative: when unsure, it waits for the task
/// to end, as before.
public enum Steering {
    public enum Verdict: Equatable, Sendable {
        /// A stop phrase (near misses count while busy): the task ends.
        case stop
        /// Words for the running task, sent with its next turn.
        case append
        /// A correction that starts with a negation: the step in flight is cut off first.
        case cancelAndAppend
        /// Unrelated: queued until the task ends.
        case queue
    }

    public struct State: Equatable, Sendable {
        public var mode: Mode
        /// A task runs in the conversation loop and can take words now (not waiting for an answer, not paused).
        public var conversation: Bool
        public init(mode: Mode, conversation: Bool) {
            self.mode = mode
            self.conversation = conversation
        }
    }

    static let negations: [[String]] = [["no"], ["nope"], ["not"], ["wait"], ["don't"], ["dont"], ["do", "not"],
                                        ["actually", "no"]]
    static let additions: [[String]] = [
        ["also"], ["and"], ["then"], ["instead"], ["actually"], ["but"], ["plus"], ["oh", "and"], ["make", "it"],
        ["make", "sure"], ["the", "other"], ["other", "one"], ["the", "next"], ["the", "previous"], ["the", "first"],
        ["the", "second"], ["the", "third"], ["the", "last"],
    ]

    public static func classify(_ transcript: String, state: State, attention: AttentionGate = .off) -> Verdict {
        if attention.isStop(transcript, busy: true) { return .stop }
        guard state.mode == .command, state.conversation else { return .queue }
        if attention.isOn { guard case .addressed = attention.check(transcript) else { return .queue } }
        let tokens = words(of: Self.words(transcript, attention: attention))
        guard tokens.count >= 2 else { return .queue }
        if negations.contains(where: { tokens.starts(with: $0) }) { return .cancelAndAppend }
        if additions.contains(where: { tokens.starts(with: $0) }) { return .append }
        return .queue
    }

    /// The words without the attention word.
    public static func words(_ transcript: String, attention: AttentionGate = .off) -> String {
        if case .addressed(let rest) = attention.check(transcript) { return rest }
        return transcript
    }

    /// Lower case, punctuation dropped (a curly apostrophe becomes a straight one).
    static func words(of text: String) -> [String] {
        let plain = text.replacingOccurrences(of: "\u{2019}", with: "'").filter { !$0.isPunctuation || $0 == "'" }
        return CommandGrammar.normalize(plain)
    }
}

/// The words that resume a task paused because the user took over (NH-227).
public enum TaskPause {
    static let phrases: Set<String> = [
        "continue", "go on", "keep going", "resume", "carry on", "go ahead", "continue the task", "ok continue",
        "okay continue", "please continue", "continue please", "you can continue",
    ]

    /// A resume phrase, addressed when the attention word is on.
    public static func isResume(_ transcript: String, attention: AttentionGate = .off) -> Bool {
        var text = transcript
        if attention.isOn {
            guard case .addressed(let rest) = attention.check(transcript) else { return false }
            text = rest
        }
        return phrases.contains(Steering.words(of: text).joined(separator: " "))
    }
}
