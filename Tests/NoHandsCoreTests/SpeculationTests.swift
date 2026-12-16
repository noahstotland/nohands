import Testing
@testable import NoHandsCore

private func atPause(_ text: String) -> PartialTranscript { PartialTranscript(text: text, stable: text, atPause: true) }

@Test func aSpeculativeCallStartsOnlyOnAllowedWordsAtAPause() {
    // (partial, at a pause, mode, attention word, words routed early or nil)
    let table: [(String, Bool, Mode, String, String?)] = [
        ("what's on my calendar tomorrow afternoon", true, .command, "", "what's on my calendar tomorrow afternoon"),
        ("computer what's on my calendar tomorrow", true, .command, "computer", "what's on my calendar tomorrow"),
        ("what's on my calendar tomorrow afternoon", false, .command, "", nil),   // between pauses: no call
        ("what's on my calendar tomorrow", true, .dictation, "", nil),
        ("what's on my calendar tomorrow", true, .command, "computer", nil),      // not addressed
        ("open safari", true, .command, "", nil),                                 // a grammar command
        ("oh no stop it now", true, .command, "", nil),                           // a stop
        ("find the file and then stop", true, .command, "", nil),                 // names a stop word
        ("tell emily it is never", true, .command, "", nil),                      // may be becoming "never mind"
        ("tell emily the meeting is canc", true, .command, "", nil),              // may be becoming "cancel"
        ("send a message to the team", true, .command, "", nil),                  // guarded verb
        ("get the old drafts deleted please", true, .command, "", nil),           // a form the guards accept
        ("quit all the apps for me", true, .command, "", nil),
        ("please do the thing and then del", true, .command, "", nil),            // may be becoming "delete"
    ]
    for (text, pause, mode, word, words) in table {
        let partial = pause ? atPause(text) : PartialTranscript(text: text, stable: text)
        #expect(SpeculativeStart.words(partial, mode: mode, grammar: CommandGrammar(), attention: AttentionGate(configured: word))
                == words, "\(text)")
    }
}

@Test func theTrackerStartsKeepsCancelsAndReusesOnTheSameWords() {
    // Each row: a stream of partials (text, at a pause, allowed), then the confirmed words; the steps, and whether the
    // call in the air is used.
    typealias Heard = (String, Bool, Bool)
    let table: [([Heard], String, [SpeculationTracker.Step], Bool)] = [
        // Same words at the close: the call is used, whatever the case and punctuation.
        ([("text sam I'm on my way", true, true)], "Text Sam, I'm on my way.", [.start("text sam I'm on my way")], true),
        // The same words heard again keep the call.
        ([("text sam I'm on my way", true, true), ("text sam I'm on my way", false, false), ("text sam I'm on my way", true, true)],
         "text sam I'm on my way", [.start("text sam I'm on my way"), .keep, .keep], true),
        // Speech goes on: the call is cancelled, and the merged words are not its request.
        ([("text sam I'm on my way", true, true), ("text sam I'm on my way and", false, false)],
         "text sam I'm on my way and I'm bringing cake", [.start("text sam I'm on my way"), .cancel], false),
        // A new pause with more words starts a new call, which the close uses.
        ([("text sam I'm on my way", true, true), ("text sam I'm on my way with cake", true, true)],
         "text sam I'm on my way with cake", [.start("text sam I'm on my way"), .start("text sam I'm on my way with cake")], true),
        // A word changed at the close: another request.
        ([("text sam I'm on my way", true, true)], "text pam I'm on my way", [.start("text sam I'm on my way")], false),
        // Words now refused (a stop said on): cancelled.
        ([("text sam I'm on my way", true, true), ("text sam I'm on my way stop", true, false)],
         "text sam I'm on my way stop", [.start("text sam I'm on my way"), .cancel], false),
    ]
    for (stream, confirmed, steps, used) in table {
        var tracker = SpeculationTracker()
        var got: [SpeculationTracker.Step] = []
        for (text, pause, allowed) in stream {
            let partial = PartialTranscript(text: text, stable: text, atPause: pause)
            got.append(tracker.heard(partial, said: text, eligible: allowed ? text : nil))
        }
        #expect(got == steps, "\(confirmed)")
        #expect(tracker.confirm(confirmed) == used, "\(confirmed)")
        #expect(tracker.words == nil)
    }
}

@Test func onlyReadsRunBeforeTheConfirmedEndOfSpeech() {
    // Every skill: a read produces data and is `none` or `reads_private`; everything else (class `none` ones that open,
    // create or change things, and `mail.draft_reply`, which makes a draft) waits.
    let reads: Set<String> = ["messages.read_thread", "contacts.find", "mail.read_message", "mail.search", "calendar.list",
                              "reminders.list", "files.find", "browser.tab_list", "browser.page_text", "clipboard.read"]
    for skill in SkillCatalog.all {
        #expect(SpeculativeStep.verdict(skill: skill.name) == (reads.contains(skill.name) ? .runsNow : .waits), "\(skill.name)")
    }
    #expect(SpeculativeStep.verdict(skill: "files.delete") == .waits)   // unknown: waits
    let call = { (name: String, fields: [String: SkillValue]) in SkillCall(name: name, fields: fields) }
    let chain = { (first: String) in
        try! SkillChain.decode([["skill": first, "fields": [String: Any]()] as [String: Any],
                                ["skill": "mail.draft", "fields": ["recipient": "sam", "attachment": ["from": 1]]]])
    }
    let steps: [(RouterStep, SpeculativeStep.Verdict)] = [
        (.planChain, .runsNow),
        (.write(body: "late", wording: "reported", call: nil), .runsNow),                        // the writer's text, held
        (.runSkill(call("messages.send", ["recipient": .text("sam"), "body": .text("hi"), "wording": .text("literal")])),
         .runsNow),                                                                             // the contact lookup first
        (.runSkill(call("calendar.list", [:])), .runsNow),
        (.runSkill(call("app.open", ["app": .text("Notes")])), .waits),
        (.runSkill(call("calendar.create", ["title": .text("lunch")])), .waits),
        (.runSkill(call("mail.send_draft", [:])), .waits),
        (.runChain(chain("files.find")), .runsNow),
        (.runCommand("new tab"), .waits),
        (.tell("say who it's for"), .waits),
        (.nothing, .waits),
    ]
    for (step, verdict) in steps { #expect(SpeculativeStep.verdict(step) == verdict, "\(step)") }
}
