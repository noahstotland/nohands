import Foundation

/// One phrase's acoustic evidence: the log-likelihood of its best alignment to the utterance's frames, and its tokens.
public struct AcousticScore: Equatable, Sendable, Codable {
    public var raw: Double
    public var tokens: Int

    public init(raw: Double, tokens: Int) {
        self.raw = raw
        self.tokens = tokens
    }
}

/// How far ahead the best candidate must be (per frame, after the token bonus): of the free transcript (negative lets a
/// candidate the audio supports nearly as well win), and of the best candidate that does something else.
public struct AcousticMargins: Equatable, Sendable {
    public var transcript: Double
    public var runnerUp: Double

    public init(transcript: Double, runnerUp: Double) {
        self.transcript = transcript
        self.runnerUp = runnerUp
    }
}

/// Whether the transcript is replaced, and why.
public enum AcousticReason: String, Codable, Sendable {
    case accepted
    /// No candidate has a finite score.
    case noCandidate
    /// The best candidate needs the exact words (NH-191's refused classes).
    case refused
    /// The best candidate is a stop phrase and no task runs.
    case noTask
    /// The best candidate is not supported well enough next to the free transcript.
    case belowTranscript
    /// Another candidate that does something else scores too close to the best.
    case runnerUpClose
}

public struct AcousticVerdict: Equatable, Sendable {
    public var reason: AcousticReason
    /// The best candidate and the best one that does something else, with their normalized scores.
    public var best: AcousticCandidate?
    public var bestScore: Double?
    public var runnerUp: AcousticCandidate?
    public var runnerUpScore: Double?
    public var transcriptScore: Double

    /// The words to act on: the best candidate when accepted.
    public var replacement: String? { reason == .accepted ? best?.text : nil }
}

/// The accept rule (NH-219): the best-scoring candidate replaces the free transcript only when it is allowed (not a
/// refused class; a stop only while a task runs), scores at least the transcript plus `margins.transcript`, and beats
/// the best candidate that does something else by `margins.runnerUp`. Scores are compared per frame after a bonus
/// per token, because the CTC head is sure of blank on most frames and so a phrase with fewer tokens loses little for
/// the speech it leaves out: without the bonus "click train" outscores "click clack goes the train" on that very audio.
public enum AcousticChoice {
    /// Added per token before comparing; calibrated on the speech benchmark (see docs/configuration.md).
    public static let tokenBonus = 6.0

    public static func normalized(_ score: AcousticScore, frames: Int, tokenBonus: Double = AcousticChoice.tokenBonus) -> Double {
        (score.raw + tokenBonus * Double(score.tokens)) / Double(max(frames, 1))
    }

    /// `tokenBonus` other than the shipped one only for the speech benchmark's sweep (`speech-bench --sweep`).
    public static func decide(transcript: AcousticScore, candidates: [(AcousticCandidate, AcousticScore)], frames: Int,
                              margins: AcousticMargins, taskRunning: Bool,
                              tokenBonus: Double = AcousticChoice.tokenBonus) -> AcousticVerdict {
        let free = normalized(transcript, frames: frames, tokenBonus: tokenBonus)
        let ranked = candidates.filter { $0.1.raw.isFinite }
            .map { ($0.0, normalized($0.1, frames: frames, tokenBonus: tokenBonus)) }
            .sorted { $0.1 > $1.1 }
        var verdict = AcousticVerdict(reason: .noCandidate, transcriptScore: free)
        guard let (best, top) = ranked.first else { return verdict }
        verdict.best = best
        verdict.bestScore = top
        if let (other, score) = ranked.first(where: { $0.0.outcome != best.outcome }) {
            verdict.runnerUp = other
            verdict.runnerUpScore = score
        }
        if best.refused {
            verdict.reason = .refused
        } else if best.source == .stop && !taskRunning {
            verdict.reason = .noTask
        } else if !free.isFinite || !(top >= free + margins.transcript) {
            verdict.reason = .belowTranscript
        } else if let other = verdict.runnerUpScore, top - other < margins.runnerUp {
            verdict.reason = .runnerUpClose
        } else {
            verdict.reason = .accepted
        }
        return verdict
    }
}
