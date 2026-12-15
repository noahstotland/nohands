import Testing
@testable import NoHandsCore

@Test func partialsThatPrepareATask() {
    let grammar = CommandGrammar()
    let computer = AttentionGate(configured: "computer")
    // (stable words, the whole partial, at a pause, mode, attention, prepare)
    let table: [(String, String, Bool, Mode, AttentionGate, Bool)] = [
        ("open my latest email and", "open my latest email and reply", false, .command, .off, true),
        ("reply to the newest message", "reply to the newest message from", false, .command, .off, true),
        ("find the cheapest flight to", "find the cheapest flight to", false, .command, .off, false),   // find <words>
        ("reply to that", "reply to that message", false, .command, .off, false),               // three stable words
        ("", "summarize this page for me", false, .command, .off, false),                         // nothing stable yet
        ("summarize this page for me", "summarize this page for me", true, .command, .off, true), // a pause: all of it
        ("type hello there my friend", "type hello there my friend", false, .command, .off, false), // a grammar command
        ("spell my name for the", "spell my name for the form", false, .command, .off, false),
        ("stop stop stop stop", "stop stop stop stop", false, .command, .off, false),
        ("open my latest email and", "open my latest email and", false, .dictation, .off, false),
        ("open my latest email and", "open my latest email and", false, .sleep, .off, false),
        ("open my latest email and", "open my latest email and", false, .command, computer, false),   // not addressed
        ("computer open my latest email and", "computer open my latest email and", false, .command, computer, true),
    ]
    for (stable, text, pause, mode, attention, prepare) in table {
        let partial = PartialTranscript(text: text, stable: stable, atPause: pause)
        #expect(EarlyStart.shouldPrepare(partial, mode: mode, grammar: grammar, attention: attention) == prepare,
                "\(text) \(mode)")
    }
}
