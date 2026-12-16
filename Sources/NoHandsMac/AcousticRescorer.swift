import Foundation
import NoHandsCore

/// One scored utterance, for the log and the speech benchmark: what was heard, what the rule decided, and how long the
/// scoring took.
public struct AcousticRecord: Sendable {
    public var heard: String
    public var verdict: AcousticVerdict
    public var candidates: Int
    public var frames: Int
    public var ms: Double
    /// Every candidate's score, kept only when asked for (the benchmark's calibration dump).
    public var scored: [(candidate: AcousticCandidate, score: AcousticScore)]?
    public var transcriptScore: AcousticScore
}

/// Puts acoustic scoring between the recognizer and the merge buffer (NH-219): for a short command-mode utterance whose
/// transcript is not already a command, scores the audio against the candidate set and returns the accepted candidate's
/// words, else the transcript as heard. The scoring model loads in the background; until it has loaded, or when it
/// cannot be downloaded or loaded, every transcript passes through as today and `notice` says so once.
public actor AcousticRescorer {
    private let margins: AcousticMargins
    private let grammar: @Sendable () -> CommandGrammar
    private let macros: Macros
    private let context: @Sendable (ContinuousClock.Instant) async -> AcousticContext
    private let notice: @Sendable (String) -> Void
    private let keepScores: Bool
    private var scorer: AcousticScorer?
    private var loading: Task<AcousticScorer?, Never>?

    public init(margins: AcousticMargins, grammar: @escaping @Sendable () -> CommandGrammar, macros: Macros = Macros(),
                keepScores: Bool = false, context: @escaping @Sendable (ContinuousClock.Instant) async -> AcousticContext,
                notice: @escaping @Sendable (String) -> Void = { _ in }) {
        self.margins = margins
        self.grammar = grammar
        self.macros = macros
        self.keepScores = keepScores
        self.context = context
        self.notice = notice
    }

    /// Starts loading the model (downloading it the first time); returns whether it is ready.
    @discardableResult
    public func load() async -> Bool {
        if scorer != nil { return true }
        let task = loading ?? Task { [notice] in
            do { return try await AcousticScorer() } catch {
                PipelineLog.warning("[acoustic] scoring model unavailable; commands are recognized as before", detail: "\(error)")
                notice("Acoustic scoring is off: its model could not load. Check the network and restart NoHands, or set acousticScoring to false")
                return nil
            }
        }
        loading = task
        scorer = await task.value
        return scorer != nil
    }

    /// The scoring model once loaded, for scoring names (plan P2); nil until then or when it cannot load.
    public func loadedScorer() -> AcousticScorer? { scorer }

    /// The words to act on for `heard`, decoded from `audio` (16 kHz) whose voice ended at `end`, and the scoring record
    /// when it was scored.
    public func rescore(_ heard: String, audio: [Float], end: ContinuousClock.Instant) async -> (text: String, record: AcousticRecord?) {
        let seconds = Double(audio.count) / 16_000
        let words = CommandGrammar.normalize(heard).count
        // The checks that need no context first: most utterances stop here.
        guard words > 0, words <= AcousticCandidates.maxWords, seconds <= AcousticCandidates.maxSeconds,
              !StopWords.isStop(heard), let scorer else { return (heard, nil) }
        let context = await context(end)
        let grammar = grammar()
        guard AcousticCandidates.shouldScore(heard, seconds: seconds, context: context, grammar: grammar, macros: macros)
        else { return (heard, nil) }
        let t0 = ContinuousClock.now
        let candidates = AcousticCandidates.build(for: heard, context: context, grammar: grammar)
        let frames: [[Float]]
        do { frames = try await scorer.frames(audio) } catch {
            PipelineLog.warning("[acoustic] scoring failed; kept the transcript", detail: "\(error)")
            return (heard, nil)
        }
        let scores = await scorer.scores([heard] + candidates.map(\.text), frames: frames)
        let pairs = Array(zip(candidates, scores.dropFirst()))
        let verdict = AcousticChoice.decide(transcript: scores[0], candidates: pairs, frames: frames.count,
                                            margins: margins, taskRunning: context.taskRunning)
        let ms = Double(t0.duration(to: .now) / .microseconds(1)) / 1000
        let record = AcousticRecord(heard: heard, verdict: verdict, candidates: candidates.count, frames: frames.count, ms: ms,
                                    scored: keepScores ? pairs.map { ($0.0, $0.1) } : nil, transcriptScore: scores[0])
        Self.log(record)
        return (verdict.replacement ?? heard, record)
    }

    private static func log(_ r: AcousticRecord) {
        func f(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "-" }
        let scores = "transcript=\(f(r.verdict.transcriptScore)) best=\(f(r.verdict.bestScore)) runnerUp=\(f(r.verdict.runnerUpScore))"
        PipelineLog.info("[acoustic] \(r.verdict.reason.rawValue) \(scores) candidates=\(r.candidates) frames=\(r.frames) "
                         + String(format: "%.0fms", r.ms),
                         detail: "heard \"\(r.heard)\" best \"\(r.verdict.best?.text ?? "")\" runner-up \"\(r.verdict.runnerUp?.text ?? "")\"")
    }
}
