import Testing
@testable import NoHandsCore

@Test func whatAnUtteranceDoesToARunningTask() {
    let running = Steering.State(mode: .command, conversation: true)
    let computer = AttentionGate(configured: "computer")
    // (words, state, attention, verdict)
    let table: [(String, Steering.State, AttentionGate, Steering.Verdict)] = [
        ("also cc Sam", running, .off, .append),
        ("And make the subject Hello.", running, .off, .append),
        ("the second link", running, .off, .append),
        ("No, the second link.", running, .off, .cancelAndAppend),
        ("Don’t send it yet", running, .off, .cancelAndAppend),
        ("wait, use the other account", running, .off, .cancelAndAppend),
        ("open Mail", running, .off, .queue),                                // unrelated: as today
        ("scroll down", running, .off, .queue),
        ("no", running, .off, .queue),                                       // one word: unsure
        ("wait", running, .off, .queue),
        ("stop", running, .off, .stop),
        ("Aboard.", running, .off, .stop),                                   // a near miss counts while busy
        ("no no no", running, .off, .stop),
        ("also cc Sam", Steering.State(mode: .command, conversation: false), .off, .queue),   // classic loop
        ("also cc Sam", Steering.State(mode: .dictation, conversation: true), .off, .queue),
        ("also cc Sam", running, computer, .queue),                          // not addressed
        ("computer, also cc Sam", running, computer, .append),
        ("Can you hear me?", running, .off, .presence),                     // NH-395: answered, never steers
        ("are you still there", running, .off, .presence),
        ("you there?", Steering.State(mode: .command, conversation: false), .off, .presence),   // nothing running
        ("can you hear me", Steering.State(mode: .dictation, conversation: true), .off, .queue), // typed as words
        ("can you hear me", running, computer, .queue),                      // not addressed
        ("computer, are you listening", running, computer, .presence),
        ("can you hear me and open Mail", running, .off, .queue),             // the whole utterance only
    ]
    for (words, state, attention, verdict) in table {
        #expect(Steering.classify(words, state: state, attention: attention) == verdict, "\(words)")
    }
    // Resume phrases for a paused task; anything else is not one.
    for (words, attention, resumes) in [("Continue.", AttentionGate.off, true), ("keep going", .off, true),
                                        ("ok, continue", .off, true), ("continue typing", .off, false),
                                        ("open Mail", .off, false), ("continue", computer, false),
                                        ("computer continue", computer, true)] {
        #expect(TaskPause.isResume(words, attention: attention) == resumes, "\(words)")
    }
}
