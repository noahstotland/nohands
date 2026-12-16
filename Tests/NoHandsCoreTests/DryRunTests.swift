import Testing
@testable import NoHandsCore

/// "dry run" (NH-393): what the prefix strips, and a stop is never a dry run: it still stops, the instant stop included.
@Test func dryRunStripsItsPrefixAndNeverTakesAStop() {
    let computer = AttentionGate(configured: "computer")
    let table: [(String, AttentionGate, String?)] = [
        ("dry run close tab", .off, "close tab"),
        ("Dry run, tell Emily I'm late.", .off, "tell Emily I'm late."),
        ("dry-run close tab", .off, "close tab"),
        ("computer, dry run close tab", computer, "computer close tab"),
        ("dry run stop dictating", .off, "stop dictating"),
        ("dry run", .off, ""),                           // the prefix alone: nothing to run
        ("dry run close tab", computer, nil),            // not addressed
        ("close tab", .off, nil),
        ("tell Sam the dry run went well", .off, nil),   // later in the phrase is no prefix
        ("dry running shoes", .off, nil),
        ("dry run stop", .off, nil),
        ("computer dry run stop", computer, nil),
        ("dry run never mind", .off, nil),
    ]
    for (said, gate, want) in table {
        #expect(DryRun.strip(said, attention: gate) == want, "\(said)")
    }
    let running = StopFastPath.State(mode: .command, taskRunning: true, speaking: false)
    for (said, gate) in [("stop", AttentionGate.off), ("dry run stop", .off), ("computer, dry run stop", computer), ("Dry-run cancel", .off)] {
        #expect(gate.isStop(said), "\(said)")
        #expect(StopFastPath.shouldStop(PartialTranscript(text: said, stable: said), state: running, attention: gate), "\(said)")
    }
}
