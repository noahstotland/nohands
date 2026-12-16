import Foundation
import Testing
@testable import NoHandsCore

@Test func correctionIsKeptOnlyWhenTheNextCommandPutsTheLastOneRight() {
    let t0 = Date(timeIntervalSince1970: 1_000)
    func entry(_ phrase: String, _ outcome: CommandLogEntry.Outcome, at: Double) -> CommandLogEntry {
        CommandLogEntry(date: t0.addingTimeInterval(at), phrase: phrase, resolver: .grammar, steps: [], outcome: outcome,
                        durationMs: 500)
    }
    let failed = CommandLogEntry.Outcome.failed("no element named tap")
    // (previous, outcome, next, outcome, seconds after the previous started) -> (meant, how) or nil
    let table: [(String, CommandLogEntry.Outcome, String, CommandLogEntry.Outcome, Double, (String, Correction.How)?)] = [
        ("close tap", failed, "close tab", .done, 3, ("close tab", .repeated)),
        ("tap", .ignored("didn't catch that"), "tab", .done, 2, ("tab", .repeated)),
        ("open male", .stopped, "open mail", .done, 4, ("open mail", .repeated)),
        ("close tap", .done, "close tab", .done, 3, nil),               // it worked: nothing to correct
        ("close tap", failed, "close tab", failed, 3, nil),             // the repeat failed too
        ("close tap", failed, "close tab", .done, 11, nil),             // past the window
        ("open mail", failed, "open safari", .done, 3, nil),            // a different command, not a repeat
        ("close tab", failed, "Close tab.", .done, 3, nil),             // same words: the recognizer was right
        ("hide grit", .done, "no, I meant hide grid", .done, 3, ("hide grid", .saidMeant)),
        ("open notes", .done, "I said open notes", .ignored(""), 2, nil),   // same words as heard
        ("open notes", .done, "no I meant", .done, 2, nil),             // nothing after the lead
    ]
    for (heard, before, said, after, at, want) in table {
        let got = Correction.detect(previous: entry(heard, before, at: 0), next: entry(said, after, at: at))
        #expect(got.map { [$0.heard, $0.meant, $0.how.rawValue] } == want.map { [heard, $0.0, $0.1.rawValue] }, "\(heard) / \(said)")
    }
    #expect(Correction.detect(previous: nil, next: entry("close tab", .done, at: 0)) == nil)
}

@Test func correctionLogKeepsTheNewestAndNeverFailsToDecode() throws {
    var log = CorrectionLog()
    for n in 0..<(CorrectionLog.limit + 3) {
        log.append(Correction(date: Date(timeIntervalSince1970: Double(n)), heard: "h\(n)", meant: "m\(n)", how: .repeated))
    }
    #expect(log.entries.count == CorrectionLog.limit && log.entries.first?.heard == "h\(CorrectionLog.limit + 2)")
    #expect(CorrectionLog.decode(try log.encoded()) == log)
    for bad in [nil, Data(), Data("{".utf8), Data(#"{"entries":[]}"#.utf8), Data(#"{"corrections":[{"heard":1}]}"#.utf8)] {
        #expect(CorrectionLog.decode(bad).entries.isEmpty)
    }
}

@Test func correctionReplayJudgesTheHeardWordsAgainstTheMeant() throws {
    let grammar = CommandGrammar()
    let vocabulary = try JSONDecoder().decode(Vocabulary.self, from: Data(#"[{"hear":["tap"],"say":"tab"}]"#.utf8))
    // (heard, meant, with the vocabulary) -> verdict
    let table: [(String, String, Bool, CorrectionReplay.Verdict)] = [
        ("close tap", "close tab", false, .misread),
        ("close tap", "close tab", true, .fixed),
        ("coffee", "copy", false, .misread),
        ("scroll town", "scroll down", false, .fixed),             // the grammar hears "town" as "down"
        ("send it to sam", "send the budget to sam", false, .model),
    ]
    for (heard, meant, vocab, want) in table {
        let c = Correction(date: Date(), heard: heard, meant: meant, how: .repeated)
        #expect(CorrectionReplay.verdict(c, grammar: grammar, vocabulary: vocab ? vocabulary : Vocabulary()) == want, "\(heard)")
    }
}
