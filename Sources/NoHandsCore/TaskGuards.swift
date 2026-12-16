import Foundation

/// Phrases that abort a running task.
public enum StopWords {
    private static let phrases: Set<String> = [
        "stop", "stop it", "stop that", "cancel", "cancel that",
        "never mind", "nevermind", "abort", "halt", "stop the task",
    ]
    /// Words that make a phrase a stop on their own.
    private static let stopTokens: Set<String> = ["stop", "cancel", "nevermind", "abort", "halt"]
    /// Words that may surround stop words without changing the meaning ("um stop", "no stop", "stop stop it").
    private static let fillerTokens: Set<String> = [
        "um", "uh", "er", "oh", "no", "wait", "please", "ok", "okay", "now", "it", "that", "the", "task",
    ]
    /// Words that may come before "stop" or "stopped" ("just stop", "hey stop").
    private static let leadTokens: Set<String> = ["um", "uh", "er", "oh", "no", "wait", "please", "ok", "okay", "alright", "all", "right", "just", "hey", "so"]
    /// Words that may follow "stop" or "stopped" in a stop ("stop doing that", "stop everything", "stop right now").
    /// Any other word gives "stop" its own object ("stop dictating", "stop the music", "stop the timer").
    private static let afterStopTokens: Set<String> = [
        "doing", "that", "this", "it", "everything", "all", "right", "now", "there", "please", "the", "task", "stop",
        "already", "immediately", "talking", "moving", "reading",
    ]
    private static let maxWordsAfterStop = 3

    /// The phrases a near miss is compared with while busy, worked out once.
    private static let nearPhrases = (phrases.subtracting(["nevermind"]) + ["no stop"]).map(NearMatch.Phrase.init)

    /// An exact stop phrase; a phrase made only of stop words and fillers with at least one stop word ("Stop, stop!",
    /// "no stop", "um stop"); "no no no"; or, after "just", "hey" and the like, "stop" or "stopped" and at most three of
    /// `afterStopTokens` ("stop doing that", "stop everything", "stopped"). "stop dictating", "stop the music" and
    /// "it stopped working" are not stops. `busy` (a task runs or NoHands is speaking): also words that sound like one
    /// stop phrase under the strict rule (`NearMatch.soundsLike`: "Aboard." is abort, "Hold." is halt) and are no phrase
    /// of the global table; a false stop then costs a retry, a missed one a wrong action. With nothing running, never.
    public static func isStop(_ transcript: String) -> Bool { isStop(transcript, busy: false) }

    /// True when any word of `transcript` is one that makes a stop phrase ("stop", "cancel", "abort", "halt", "never
    /// mind"), or the last word may be the start of one ("never", "canc"): the words may be, or be becoming, a stop.
    /// Speculative start (plan P1) never sends such words to a model.
    public static func mayBeStop(_ transcript: String) -> Bool {
        let tokens = CommandGrammar.normalize(transcript).joined(separator: " ")
            .replacingOccurrences(of: "never mind", with: "nevermind").split(separator: " ").map(String.init)
        if tokens.contains(where: { stopTokens.contains($0) || $0.hasPrefix("stop") }) { return true }
        guard let last = tokens.last, last.count >= 3 else { return false }
        return stopTokens.contains { $0.hasPrefix(last) }
    }

    public static func isStop(_ transcript: String, busy: Bool) -> Bool {
        if let rest = DryRun.afterPrefix(transcript) { return isStop(rest, busy: busy) }   // "dry run stop" stops
        let phrase = CommandGrammar.normalize(transcript).joined(separator: " ")
        if phrases.contains(phrase) { return true }
        if busy, CommandGrammar.exact[phrase] == nil {
            let heard = NearMatch.Phrase(CommandCanonical.fold(phrase))
            if nearPhrases.contains(where: { NearMatch.soundsLike(heard, $0) }) { return true }
        }
        let tokens = phrase.replacingOccurrences(of: "never mind", with: "nevermind").split(separator: " ").map(String.init)
        if tokens.contains(where: stopTokens.contains), tokens.allSatisfy({ stopTokens.contains($0) || fillerTokens.contains($0) }) {
            return true
        }
        if tokens.count >= 3, tokens.allSatisfy({ $0 == "no" }) { return true }
        let rest = tokens.drop(while: leadTokens.contains)
        guard let first = rest.first, first == "stop" || first == "stopped" else { return false }
        let after = rest.dropFirst()
        return after.count <= maxWordsAfterStop && after.allSatisfy(afterStopTokens.contains)
    }
}

/// Ctrl-C while a task runs: the first one stops the task (like "stop"), a second one exits at once.
public struct InterruptPolicy: Sendable {
    public enum Response: Equatable, Sendable { case stopTask, exitNow }
    /// Conventional status for a process ended by SIGINT.
    public static let exitStatus: Int32 = 130
    private var count = 0

    public init() {}

    public mutating func interrupt() -> Response {
        count += 1
        return count == 1 ? .stopTask : .exitNow
    }
}

/// Detects a task loop proposing the same actions over and over, or going back and forth between two batches.
public struct RepeatDetector: Sendable {
    public enum Loop: Equatable, Sendable {
        /// `limit` identical batches in a row.
        case same
        /// Four batches in a row alternating between two different ones: A, B, A, B.
        case alternating
    }

    public let limit: Int
    private var recent: [[Action]] = []

    public init(limit: Int = 3) { self.limit = max(1, limit) }

    /// The loop the last recorded batches make, or nil. An empty list resets the detector.
    public mutating func record(_ actions: [Action]) -> Loop? {
        guard !actions.isEmpty else { recent = []; return nil }
        recent.append(actions)
        if recent.count > max(limit, 4) { recent.removeFirst() }
        if recent.count >= limit, recent.suffix(limit).allSatisfy({ $0 == actions }) { return .same }
        if recent.count >= 4 {
            let last = Array(recent.suffix(4))
            if last[0] == last[2], last[1] == last[3], last[0] != last[1] { return .alternating }
        }
        return nil
    }
}

/// Whether two observations show the same screen state.
public enum Settle {
    /// `media` is compared too: media without a control (`playing` with none found) comes from Mac-wide audio.
    public static func same(_ a: ScreenObservation, _ b: ScreenObservation) -> Bool {
        sameFrame(a, b) && signature(a.elements) == signature(b.elements)
    }

    /// Same screen state apart from element values: the same app, window, URL, surface, media and the same
    /// elements (by role, title and states). A ticking clock or counter differs only this way.
    static func sameExceptValues(_ a: ScreenObservation, _ b: ScreenObservation) -> Bool {
        sameFrame(a, b) && identities(a.elements) == identities(b.elements)
    }

    /// The element identities whose values (compared as a group) differ between two readings.
    static func changedValues(_ a: ScreenObservation, _ b: ScreenObservation) -> Set<String> {
        let (x, y) = (valueGroups(a.elements), valueGroups(b.elements))
        return Set(x.keys).union(y.keys).filter { x[$0] != y[$0] }
    }

    private static func sameFrame(_ a: ScreenObservation, _ b: ScreenObservation) -> Bool {
        a.app == b.app && a.windowTitle == b.windowTitle && a.url == b.url && a.surface == b.surface && a.media == b.media
    }

    /// Numbers (and refs) are left out: a re-snapshot renumbers the same screen.
    private static func signature(_ elements: [ObservedElement]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for e in elements { counts[identity(e) + "\u{1F}" + (e.value ?? ""), default: 0] += 1 }
        return counts
    }

    private static func identity(_ e: ObservedElement) -> String {
        e.role + "\u{1F}" + e.title + "\u{1F}" + e.states.joined(separator: ",")
    }

    private static func identities(_ elements: [ObservedElement]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for e in elements { counts[identity(e), default: 0] += 1 }
        return counts
    }

    private static func valueGroups(_ elements: [ObservedElement]) -> [String: [String]] {
        var groups: [String: [String]] = [:]
        for e in elements { groups[identity(e), default: []].append(e.value ?? "") }
        return groups.mapValues { $0.sorted() }
    }
}
