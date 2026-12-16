import Foundation

/// One acoustic scoring setting: the two margins in the config and the token bonus in `AcousticChoice`.
public struct AcousticSetting: Hashable, Sendable {
    public var transcript: Double
    public var runnerUp: Double
    public var tokenBonus: Double

    public init(transcript: Double, runnerUp: Double, tokenBonus: Double) {
        self.transcript = transcript
        self.runnerUp = runnerUp
        self.tokenBonus = tokenBonus
    }

    public var margins: AcousticMargins { AcousticMargins(transcript: transcript, runnerUp: runnerUp) }
}

/// The retune of acoustic scoring (P3): one replay of a corpus scores every eligible utterance once, then each setting
/// is decided again from those scores, so a sweep over many settings costs one run. A replaced utterance is judged as
/// if the replacement had been heard on its own: what the merge window would then have done is not replayed.
public enum AcousticSweep {
    /// One scored utterance: the words heard, the transcript's own score and every candidate's.
    public struct Utterance: Sendable {
        public var heard: String
        public var transcript: AcousticScore
        public var candidates: [(AcousticCandidate, AcousticScore)]
        public var frames: Int
        public var taskRunning: Bool

        public init(heard: String, transcript: AcousticScore, candidates: [(AcousticCandidate, AcousticScore)], frames: Int,
                    taskRunning: Bool) {
            self.heard = heard; self.transcript = transcript; self.candidates = candidates
            self.frames = frames; self.taskRunning = taskRunning
        }
    }

    /// One corpus file: what was expected, the utterances released as heard with scoring off, and those of them that
    /// were scored.
    public struct File: Sendable {
        public var expect: SpeechExpect
        public var short: Bool
        public var heard: [String]
        public var scored: [Utterance]

        public init(expect: SpeechExpect, short: Bool, heard: [String], scored: [Utterance]) {
            self.expect = expect; self.short = short; self.heard = heard; self.scored = scored
        }
    }

    /// The utterances `file` releases under `setting` (nil: scoring off): each scored one the rule accepts is replaced.
    public static func heard(_ file: File, setting: AcousticSetting?) -> [String] {
        guard let setting else { return file.heard }
        var out = file.heard
        for u in file.scored {
            let verdict = AcousticChoice.decide(transcript: u.transcript, candidates: u.candidates, frames: u.frames,
                                                margins: setting.margins, taskRunning: u.taskRunning,
                                                tokenBonus: setting.tokenBonus)
            if let text = verdict.replacement, let i = out.firstIndex(of: u.heard) { out[i] = text }
        }
        return out
    }

    /// One setting's counts over the corpus.
    public struct Row: Equatable, Sendable {
        /// nil: scoring off.
        public var setting: AcousticSetting?
        public var files = 0
        public var correct = 0
        /// Commands and stops that ran something else.
        public var wrong = 0
        public var falseAccepts = 0
        public var toModel = 0
        public var shortFiles = 0
        public var shortCorrect = 0

        public var accuracy: Double { files == 0 ? 0 : Double(correct) / Double(files) }
        public var shortAccuracy: Double { shortFiles == 0 ? 0 : Double(shortCorrect) / Double(shortFiles) }
    }

    /// Counts every setting (and scoring off) over `files`; `verdict` judges one file's released utterances.
    public static func rows(_ files: [File], settings: [AcousticSetting],
                            verdict: (Int, [String]) -> SpeechVerdict) -> [Row] {
        ([nil] + settings.map(Optional.some)).map { setting in
            var row = Row(setting: setting)
            for (i, file) in files.enumerated() {
                let v = verdict(i, heard(file, setting: setting))
                guard v != .invalid else { continue }
                row.files += 1
                if v == .correct { row.correct += 1 }
                if v == .wrong { row.wrong += 1 }
                if v == .falseAccept { row.falseAccepts += 1 }
                if v == .model { row.toModel += 1 }
                if file.short {
                    row.shortFiles += 1
                    if v == .correct { row.shortCorrect += 1 }
                }
            }
            return row
        }
    }

    /// The grid swept by default: margins inside the config's clamps, the shipped values and the token bonus among them.
    public static func grid(current: AcousticSetting) -> [AcousticSetting] {
        let transcripts = Set([-0.3, -0.2, -0.1, -0.05, 0, 0.05, 0.1, 0.2, current.transcript])
        let runnerUps = Set([0, 0.1, 0.2, 0.3, 0.5, 0.8, current.runnerUp])
        let bonuses = Set([4, 6, 8, current.tokenBonus])
        return transcripts.sorted().flatMap { t in
            runnerUps.sorted().flatMap { r in bonuses.sorted().map { AcousticSetting(transcript: t, runnerUp: r, tokenBonus: $0) } }
        }
    }

    /// The setting to use: the most correct files with no more wrong commands and no more false accepts than scoring
    /// off, then the most short commands right, then the one nearest `current`. nil when none is more often correct
    /// than scoring off: keep it off.
    public static func recommend(_ rows: [Row], current: AcousticSetting) -> Row? {
        guard let off = rows.first(where: { $0.setting == nil }) else { return nil }
        func distance(_ s: AcousticSetting) -> Double {
            abs(s.transcript - current.transcript) + abs(s.runnerUp - current.runnerUp) + abs(s.tokenBonus - current.tokenBonus) / 10
        }
        let safe = rows.filter { $0.setting != nil && $0.wrong <= off.wrong && $0.falseAccepts <= off.falseAccepts && $0.correct > off.correct }
        return safe.min { a, b in
            if a.correct != b.correct { return a.correct > b.correct }
            if a.shortCorrect != b.shortCorrect { return a.shortCorrect > b.shortCorrect }
            return distance(a.setting!) < distance(b.setting!)
        }
    }
}
