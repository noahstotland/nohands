import Foundation

/// Decides how long to hold a finished transcript before acting on it, so a speaker who pauses mid-command
/// ("click the … back button") gets both halves treated as one request instead of two broken ones.
public struct UtteranceMerger: Sendable {
    public var windowMs: Int
    public var unfinishedWindowMs: Int
    /// The hold for a complete command that ends on a command word ("click", "hide", "find"): it may be all there is,
    /// or the start of "click … save".
    public var completeWindowMs: Int

    public init(windowMs: Int = 500, unfinishedWindowMs: Int = 1500, completeWindowMs: Int = 600) {
        self.windowMs = windowMs
        self.unfinishedWindowMs = unfinishedWindowMs
        self.completeWindowMs = completeWindowMs
    }

    /// Words that cannot end a sentence: the speaker is still going.
    static let functionWords: Set<String> = [
        "the", "a", "an", "to", "and", "or", "of", "in", "on", "at", "into", "onto", "for", "with", "then",
        "um", "uh", "er", "like", "no", "wait", "actually",
    ]
    /// Command verbs that usually take more words, though some ("click", "hide", "find") are whole commands alone.
    static let commandWords: Set<String> = [
        "click", "press", "open", "type", "write", "select", "go", "move", "scroll", "zoom", "hit", "tap",
        "switch", "show", "hide", "find", "search",
    ]
    /// Words that practically never end a command.
    static let danglingWords = functionWords.union(commandWords)

    /// True when the transcript ends in a word that leaves the command hanging, or is a `spell` phrase: spelling
    /// pauses between letters, and a split phrase would type half a password and send the rest to the model.
    public static func isUnfinished(_ transcript: String) -> Bool {
        let words = transcript.split(whereSeparator: { $0.isWhitespace })
        if words.first?.lowercased().trimmingCharacters(in: .punctuationCharacters) == "spell" { return true }
        guard let last = words.last else { return false }
        let word = last.lowercased().trimmingCharacters(in: .punctuationCharacters)
        return danglingWords.contains(word)
    }

    /// `isComplete` says the transcript already parses as a full grammar command and can run at once. A complete
    /// command that ends on a command word waits `completeWindowMs`; one that ends on a function word ("delete the"),
    /// or a `spell` phrase, still waits `unfinishedWindowMs`.
    public func hold(for transcript: String, isComplete: Bool) -> Duration {
        if Self.isUnfinished(transcript) {
            return .milliseconds(isComplete && Self.endsOnCommandWord(transcript) ? completeWindowMs : unfinishedWindowMs)
        }
        if isComplete { return .zero }
        return .milliseconds(windowMs)
    }

    /// The last word is a command word and the phrase is not a `spell` phrase.
    static func endsOnCommandWord(_ transcript: String) -> Bool {
        let words = transcript.split(whereSeparator: { $0.isWhitespace }).map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        guard let last = words.last, words.first != "spell" else { return false }
        return commandWords.contains(last)
    }

    public static func merge(_ first: String, _ second: String) -> String {
        let a = first.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = second.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return a + " " + b
    }
}
