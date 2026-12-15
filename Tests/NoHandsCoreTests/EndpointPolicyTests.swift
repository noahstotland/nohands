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
        ("click", .command, "", .middle),                      // an optional continuation ("click … save"), held after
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
        ("click", .middle, .middle),                           // an optional continuation, not a name
        ("open youtube", .middle, .middle),                    // a known site name: always at hand
        ("open google", .long, .long),                         // "google maps" is a known site too
        ("open reddit in safari", .long, .long),               // the app name may go on
    ]
    for (text, withNames, without) in table {
        #expect(policy.wait(for: text, mode: .command, known: known) == withNames, "\(text)")
        #expect(policy.wait(for: text, mode: .command) == without, "\(text)")
    }
    #expect(policy.wait(for: "click save", mode: .dictation, known: known) == .long)   // dictated words
}

@Test func packCommandsWaitByWhatTheirActionDoes() {
    let policy = EndpointPolicy(grammar: CommandGrammar())
    let chrome = "com.google.Chrome", finder = "com.apple.finder", mail = "com.apple.mail"
    // (front app, phrase, wait, acts on the early pass's words at the full silence)
    let table: [(String?, String, EndpointWait, Bool)] = [
        (chrome, "duplicate tab", .middle, false),             // a menu step names a fixed title
        (finder, "new folder", .middle, false),
        (mail, "reply all", .middle, false),
        ("com.apple.Terminal", "clear scrollback", .middle, false),
        (finder, "close window", .long, true),                 // the menu item closes
        (finder, "move to trash", .long, true),                // asks first; a guarded chord
        (mail, "send message", .long, true),
        ("com.apple.MobileSMS", "press enter", .long, true),   // Return sends there
        ("com.apple.Terminal", "press enter", .middle, false),
        ("com.tinyspeck.slackmacgap", "jump to general", .long, false),   // a typing lead: the name may go on
        (nil, "new folder", .long, false),                     // no front app: not a command (the bench's old blind spot)
    ]
    for (app, text, wait, held) in table {
        #expect(policy.wait(for: text, mode: .command, frontmost: app) == wait, "\(text) in \(app ?? "none")")
        #expect(policy.isHeldForSafety(text, mode: .command, frontmost: app) == held, "\(text) in \(app ?? "none")")
    }
}

@Test func onlyAWholeUndoableCommandTakesAnOptionalContinuation() {
    let policy = EndpointPolicy(grammar: CommandGrammar())
    // (phrase, takes an optional continuation, wait)
    let table: [(String, Bool, EndpointWait)] = [
        ("volume up", true, .middle), ("volume down three", true, .middle), ("play", true, .middle),
        ("skip back", true, .middle), ("right click", true, .middle), ("double click", true, .middle),
        ("zoom in", true, .middle), ("hide", true, .middle),
        ("mute", false, .middle), ("scroll down", false, .middle), ("go back", false, .middle),
        ("delete the", false, .long),                          // ends on a function word: still being said
        ("spell kilo", false, .long), ("type hello", false, .long), ("open safari", false, .long),
        ("close tab", false, .long),                           // destructive
    ]
    for (text, optional, wait) in table {
        #expect(policy.takesOptionalContinuation(text, mode: .command) == optional, "\(text)")
        #expect(policy.wait(for: text, mode: .command) == wait, "\(text)")
    }
    #expect(!policy.takesOptionalContinuation("volume up", mode: .dictation))
    var off = policy   // partial transcripts off: nothing would hear the argument coming, so they wait as before
    off.optionalContinuations = false
    for text in ["volume up", "right click", "zoom in", "play"] {
        #expect(!off.takesOptionalContinuation(text, mode: .command), "\(text)")
        #expect(off.wait(for: text, mode: .command) != .middle, "\(text)")
    }
}

@Test func theEndOfTurnSignalClosesCompleteCommandsAndTaskRequestsOnly() {
    // (phrase, mode, attention word, may close on the end-of-utterance signal)
    let table: [(String, Mode, String, Bool)] = [
        ("make it bigger", .command, "", true),                // a task request
        ("type hello world", .command, "", true), ("search for pancake recipes", .command, "", true),
        ("open safari", .command, "", true), ("volume up", .command, "", true),
        ("close tab", .command, "", false),                    // destructive
        ("empty trash", .command, "", false),                  // asks first
        ("press command delete", .command, "", false),
        ("click send", .command, "", false), ("click place order", .command, "", false),   // names a guarded verb
        ("send bob a message saying i am running late", .command, "", false),             // a request that sends
        ("close all my finder windows", .command, "", false), ("quit slack", .command, "", false),
        ("order more paper towels on amazon", .command, "", false), ("exit slack", .command, "", false),
        ("get the old drafts deleted", .command, "", false),   // forms the task guards accept
        ("yes", .command, "", false), ("do it please", .command, "", false),   // may confirm a held send
        ("press enter", .command, "", false),                  // may send, the front app unknown
        ("hide grit", .command, "", false),                    // a near miss
        ("open the", .command, "", false),                     // ends on a function word
        ("spell kilo", .command, "", false),
        ("stop", .command, "", false),                         // already the short wait
        ("make it bigger", .dictation, "", false), ("make it bigger", .sleep, "", false),
        ("computer make it bigger", .command, "computer", true),
        ("make it bigger", .command, "computer", false),       // not addressed
    ]
    for (text, mode, word, closes) in table {
        let policy = EndpointPolicy(grammar: CommandGrammar(), attention: AttentionGate(configured: word))
        #expect(policy.closesOnEndOfTurn(text, mode: mode) == closes, "\(text) \(mode) \(word)")
    }
}
