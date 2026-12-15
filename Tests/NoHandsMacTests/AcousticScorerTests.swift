import Foundation
import Testing
@testable import NoHandsMac

@Test func ctcAlignmentScoresTheBestPathOverEveryFrame() {
    // Tokens 0 and 1, blank 2; each frame gives one symbol log-probability -1 and the others -5.
    func frames(_ symbols: [Int]) -> [[Float]] { symbols.map { s in (0..<3).map { $0 == s ? -1 : -5 } } }
    // (case, tokens, frames' likely symbols, score)
    let table: [(String, [Int], [Int], Double)] = [
        ("each frame on its symbol", [0, 1], [2, 0, 2, 1, 2], -5),
        ("a token held over frames", [0], [0, 0, 0], -3),
        ("a token the audio lacks pays for one frame", [0, 1], [2, 0, 2, 2], -8),
        ("a repeat needs a blank between", [0, 0], [0, 0], -.infinity),
        ("a repeat with room for the blank", [0, 0], [0, 2, 0], -3),
        ("more tokens than frames", [0, 1, 0], [0, 1], -.infinity),
        ("no tokens", [], [2, 2], -.infinity),
    ]
    for (name, tokens, likely, score) in table {
        #expect(AcousticScorer.alignment(tokens, frames: frames(likely), blank: 2) == score, "\(name)")
    }
}
