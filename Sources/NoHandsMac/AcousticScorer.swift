import FluidAudio
import Foundation
import NoHandsCore

/// Scores whole phrases against one utterance's audio with FluidAudio's Parakeet CTC 110M encoder (NH-219): the audio
/// is encoded once into per-frame token log-probabilities (80 ms frames), then each phrase gets the log-likelihood of
/// its best CTC alignment over every frame (blanks allowed between and around its tokens). All phrases are scored on the
/// same frames, so their scores compare directly. The model (about 100 MB) downloads to FluidAudio's cache on first use.
public actor AcousticScorer {
    private let spotter: CtcKeywordSpotter
    private let tokenizer: CasedTokenizer
    private let blank: Int
    private var tokenCache: [String: [Int]] = [:]

    public init() async throws {
        let models = try await CtcModels.downloadAndLoad(variant: .ctc110m)
        spotter = CtcKeywordSpotter(models: models)
        tokenizer = try CasedTokenizer(directory: CtcModels.defaultCacheDirectory(for: .ctc110m))
        blank = spotter.blankId
    }

    /// The audio's per-frame log-probabilities. With an empty vocabulary the spotter only encodes.
    public func frames(_ samples: [Float]) async throws -> [[Float]] {
        try await spotter.spotKeywordsWithLogProbs(audioSamples: samples, customVocabulary: CustomVocabularyContext(terms: [])).logProbs
    }

    /// Each phrase's score on `frames`, in the written form both sides are compared in (`AcousticCandidates.written`).
    /// A phrase with no tokens, or more than the frames can hold, scores `-infinity`.
    public func scores(_ phrases: [String], frames: [[Float]]) -> [AcousticScore] {
        phrases.map { phrase in
            let written = AcousticCandidates.written(phrase)
            let tokens: [Int]
            if let cached = tokenCache[written] { tokens = cached } else {
                tokens = tokenizer.encode(written)
                if tokenCache.count > 20_000 { tokenCache.removeAll() }
                tokenCache[written] = tokens
            }
            return AcousticScore(raw: Self.alignment(tokens, frames: frames, blank: blank), tokens: tokens.count)
        }
    }

    /// The Viterbi CTC alignment log-likelihood of `tokens` over all of `frames`: the path runs through the
    /// blank-expanded sequence `[B, t1, B, t2, …, tN, B]`, staying on a symbol, moving to the next, or skipping a blank
    /// between two different tokens, and ends on the last token or the final blank.
    static func alignment(_ tokens: [Int], frames: [[Float]], blank: Int) -> Double {
        guard !tokens.isEmpty, !frames.isEmpty else { return -.infinity }
        let symbols = tokens.flatMap { [blank, $0] } + [blank]
        let count = symbols.count
        let none = -Double.infinity
        func emit(_ frame: [Float], _ symbol: Int) -> Double { symbol >= 0 && symbol < frame.count ? Double(frame[symbol]) : none }
        var previous = [Double](repeating: none, count: count)
        previous[0] = emit(frames[0], symbols[0])
        previous[1] = emit(frames[0], symbols[1])
        var current = previous
        for t in 1..<frames.count {
            let frame = frames[t]
            for s in 0..<count {
                var best = previous[s]
                if s > 0 { best = max(best, previous[s - 1]) }
                if s > 1, symbols[s] != blank, symbols[s] != symbols[s - 2] { best = max(best, previous[s - 2]) }
                current[s] = best == none ? none : best + emit(frame, symbols[s])
            }
            swap(&previous, &current)
        }
        return max(previous[count - 1], previous[count - 2])
    }
}
