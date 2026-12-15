import Foundation

/// SentencePiece-style BPE over the CTC model's own `tokenizer.json`, keeping case (NH-219). FluidAudio's tokenizer
/// lowercases first, but the Parakeet CTC 110M head writes cased text ("▁L" for a sentence-initial "Left"), and a
/// short command is mostly its first word, so its score depends on that capital.
struct CasedTokenizer: Sendable {
    private let vocab: [String: Int]
    private let ranks: [String: Int]
    private let unknown: Int

    init(directory: URL) throws {
        let data = try Data(contentsOf: directory.appendingPathComponent("tokenizer.json"))
        let model = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["model"] as? [String: Any]
        guard let vocab = model?["vocab"] as? [String: Int], let merges = model?["merges"] as? [Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.vocab = vocab
        var ranks: [String: Int] = [:]
        for (rank, merge) in merges.enumerated() {
            // A merge is "a b" in older files and ["a", "b"] in newer ones.
            if let pair = merge as? String { ranks[pair] = rank } else if let pair = merge as? [String], pair.count == 2 { ranks[pair.joined(separator: " ")] = rank }
        }
        self.ranks = ranks
        unknown = vocab["<unk>"] ?? 0
    }

    /// The token ids of `text`, each word starting with the word-boundary piece.
    func encode(_ text: String) -> [Int] {
        text.precomposedStringWithCompatibilityMapping.split(whereSeparator: \.isWhitespace).flatMap { word -> [Int] in
            var pieces = ["▁"] + word.map(String.init)
            while pieces.count > 1 {
                var best: (rank: Int, at: Int)?
                for i in 0..<(pieces.count - 1) {
                    if let rank = ranks[pieces[i] + " " + pieces[i + 1]], rank < (best?.rank ?? .max) { best = (rank, i) }
                }
                guard let at = best?.at else { break }
                pieces.replaceSubrange(at...(at + 1), with: [pieces[at] + pieces[at + 1]])
            }
            return pieces.map { vocab[$0] ?? unknown }
        }
    }
}
