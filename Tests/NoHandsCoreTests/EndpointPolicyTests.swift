import Testing
@testable import NoHandsCore

@Test func endpointWaitFollowsWhatWasSaid() {
    // (partial transcript, mode, attention word, expected wait)
    let table: [(String, Mode, String, EndpointWait)] = [
        ("show numbers", .command, "", .short),              // easy to undo, nothing longer starts with it
        ("hide numbers", .command, "", .short),
        ("show grid", .command, "", .short),
        ("dictation mode", .command, "", .short),             // switching mode is undone by switching back
        ("scroll down five", .command, "", .short),
        ("go to sleep", .command, "", .short),               // "go to sleep five" only parses as a site name
        ("start dictating", .command, "", .short),
        ("stop", .command, "", .short),
        ("Stop.", .command, "", .short),
        ("scroll down", .command, "", .middle),               // "scroll down five" may follow
        ("move left", .command, "", .middle),
        ("click five", .command, "", .middle),                 // a click is not easy to undo
        ("hide grit", .command, "", .middle),                  // a near miss of "hide grid"
        ("go back", .command, "", .middle),
        ("new tab", .command, "", .middle),
        ("close tab", .command, "", .long),                    // destructive
        ("press delete", .command, "", .long),
        ("empty trash", .command, "", .long),                  // asks first
        ("type hello", .command, "", .long),                   // the words may go on
        ("open safari", .command, "", .long),
        ("click", .command, "", .long),                        // dangling word
        ("make it bigger", .command, "", .long),               // a task request
        ("stop dictating", .dictation, "", .middle),           // dictation commands: never the short pause
        ("command mode", .dictation, "", .middle),
        ("capitalize that", .dictation, "", .middle),
        ("scratch that", .dictation, "", .long),               // deletes: the full silence, as in command mode
        ("replace coffee with tea", .dictation, "", .long),    // names words that may go on
        ("delete the last sentence", .dictation, "", .long),
        ("select the line", .dictation, "", .long),            // what follows would be typed over it
        ("go to the end of the line", .dictation, "", .middle),
        ("show numbers", .dictation, "", .long),               // dictated words
        ("stop", .dictation, "", .long),                       // typed in dictation
        ("show numbers", .sleep, "", .long),
        ("computer show numbers", .command, "computer", .short),
        ("show numbers", .command, "computer", .long),          // not addressed
        ("computer", .command, "computer", .long),
        ("stop", .command, "computer", .short),                 // a stop is never gated
    ]
    for (text, mode, word, expected) in table {
        let policy = EndpointPolicy(grammar: CommandGrammar(), attention: AttentionGate(configured: word))
        #expect(policy.wait(for: text, mode: mode) == expected, "\(text) \(mode) \(word)")
    }
}

@Test func onlyDestructiveAndConfirmCommandsAreHeldForSafety() {
    let policy = EndpointPolicy(grammar: CommandGrammar())
    for (text, held) in [("close tab", true), ("press delete", true), ("empty trash", true), ("type hello", false),
                         ("go back", false), ("stop", false), ("make it bigger", false)] {
        #expect(policy.isHeldForSafety(text, mode: .command) == held, "\(text)")
    }
    #expect(!policy.isHeldForSafety("delete that", mode: .dictation))
}
