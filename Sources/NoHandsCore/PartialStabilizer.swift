import Foundation

/// What the recognizer has heard of an utterance still being spoken. `stable` is the leading part two successive
/// partials agree on (a clip cut mid-word has an unstable tail); at a pause the whole partial is stable.
public struct PartialTranscript: Equatable, Sendable {
    public var text: String
    public var stable: String
    public var atPause: Bool

    public init(text: String, stable: String, atPause: Bool = false) {
        self.text = text
        self.stable = stable
        self.atPause = atPause
    }
}

/// Keeps the words two successive partials of one utterance agree on.
public struct PartialStabilizer: Sendable {
    private var last: [String] = []

    public init() {}

    /// The newest partial, with as stable the leading words it shares with the one before (compared normalized,
    /// returned in the newest partial's own words).
    public mutating func update(_ text: String) -> PartialTranscript {
        let raw = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let keys = raw.map { CommandGrammar.normalize($0).joined(separator: " ") }
        let agreed = zip(keys, last).prefix(while: { $0 == $1 }).count
        last = keys
        return PartialTranscript(text: text, stable: raw.prefix(agreed).joined(separator: " "))
    }

    /// A partial decoded at a pause: the speaker stopped, so all of it counts. The next utterance starts afresh.
    public mutating func atPause(_ text: String) -> PartialTranscript {
        last = []
        return PartialTranscript(text: text, stable: text, atPause: true)
    }

    public mutating func reset() { last = [] }
}

/// Stops a running task (or the app's speech) from a partial transcript, before the utterance has ended.
public enum StopFastPath {
    public struct State: Equatable, Sendable {
        public var mode: Mode
        public var taskRunning: Bool
        public var speaking: Bool
        public init(mode: Mode, taskRunning: Bool, speaking: Bool) {
            self.mode = mode
            self.taskRunning = taskRunning
            self.speaking = speaking
        }
    }

    /// Only in command mode while a task runs or the app speaks: never in dictation (the words are typed), sleep or
    /// when idle. The newest partial must be a stop phrase and, outside a pause, wholly stable (the last two partials
    /// agree on all of it), so "stop the", which may go on to "stop the music", waits for the next decode; two partials
    /// that both end there (a hesitation of one decode), or a pause, let the whole partial decide. A miss falls through to the normal path.
    public static func shouldStop(_ partial: PartialTranscript, state: State, attention: AttentionGate = .off) -> Bool {
        guard state.mode == .command, state.taskRunning || state.speaking else { return false }
        guard attention.isStop(partial.text) else { return false }
        return partial.atPause || CommandGrammar.normalize(partial.stable) == CommandGrammar.normalize(partial.text)
    }
}

/// When the next partial decode is due: three times the last decode's time, kept between 150 and 250 ms.
public struct PartialCadence: Sendable {
    public static let minMs = 150, maxMs = 250
    public private(set) var intervalMs = PartialCadence.minMs

    public init() {}

    public mutating func record(decodeMs: Int) {
        intervalMs = min(Self.maxMs, max(Self.minMs, 3 * decodeMs))
    }

    /// `sinceLastMs` is the audio time since the last partial was asked for.
    public func isDue(sinceLastMs: Int) -> Bool { sinceLastMs >= intervalMs }
}
