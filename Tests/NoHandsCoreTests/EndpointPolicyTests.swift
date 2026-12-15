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
    for (text, held) in [("close tab", true), ("press command delete", true), ("empty trash", true), ("type hello", false),
                         ("go back", false), ("stop", false), ("make it bigger", false)] {
        #expect(policy.isHeldForSafety(text, mode: .command) == held, "\(text)")
    }
    #expect(!policy.isHeldForSafety("delete that", mode: .dictation))
}

@Test func textDeletionsTheAppCanUndoCloseAtTheMiddleWaitAndDestructiveCommandsDoNot() {
    let policy = EndpointPolicy(grammar: CommandGrammar())
    let table: [(String, EndpointWait)] = [
        ("backspace", .middle), ("delete that", .middle), ("delete word", .middle), ("press delete", .middle),
        ("forward delete", .middle), ("delete the last sentence", .middle), ("delete line", .middle),
        ("press command delete", .long),                       // moves a file to the Trash in Finder
        ("close tab", .long), ("close window", .long), ("quit app", .long), ("lock screen", .long), ("empty trash", .long),
    ]
    for (text, expected) in table { #expect(policy.wait(for: text, mode: .command) == expected, "\(text)") }
    #expect(policy.wait(for: "send message", mode: .command, frontmost: "com.apple.mail") == .long)   // asks first
}

@Test func aCommandNamingAKnownTargetClosesAtTheMiddleWait() {
    let known = KnownTargets(elements: ["Save", "Cancel"], apps: ["Safari", "Safari Technology Preview", "Notes"],
                             menus: ["Save As…"], tabs: ["YouTube"])
    let policy = EndpointPolicy(grammar: CommandGrammar())
    // (phrase, wait with the names at hand, wait without)
    let table: [(String, EndpointWait, EndpointWait)] = [
        ("click save", .middle, .long),
        ("open notes", .middle, .long),
        ("open safari", .long, .long),                         // another app name starts with it
        ("menu save as", .middle, .long),
        ("switch to the youtube tab", .middle, .long),
        ("type save", .long, .long),
        ("click", .long, .long),                               // dangling word
    ]
    for (text, withNames, without) in table {
        #expect(policy.wait(for: text, mode: .command, known: known) == withNames, "\(text)")
        #expect(policy.wait(for: text, mode: .command) == without, "\(text)")
    }
    #expect(policy.wait(for: "click save", mode: .dictation, known: known) == .long)   // dictated words
}
