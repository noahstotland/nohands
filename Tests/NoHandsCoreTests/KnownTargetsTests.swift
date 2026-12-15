import Testing
@testable import NoHandsCore

@Test func aCommandClosesOnAKnownTargetOnlyWhenTheNameIsWholeAndNothingLongerStartsWithIt() {
    let elements = ["Save", "Save As…", "Don’t Save", "Cancel", "Send", "Café menu", "Second result", "Second result details"]
    let known = KnownTargets(elements: elements, apps: ["Safari", "Notes", "Notes Helper", "Mail"],
                             menus: ["Save", "Save As…", "File Save As…", "Empty Trash"],
                             tabs: ["YouTube - Night game highlights", "Inbox (3)"])
    // (phrase, known targets, closes at the middle wait)
    let table: [(String, KnownTargets, Bool)] = [
        ("click don't save", known, true),             // a curly apostrophe in the title
        ("click cafe menu", known, true),              // accents and case folded
        ("double click second result details", known, true),
        ("click save", known, false),                  // "save as" starts with it
        ("click second result", known, false),         // so does "second result details"
        ("click sav", known, false),                   // a prefix is not a name
        ("click save button", known, false),           // not an exact title
        ("click send", known, false),                  // sends: never early
        ("click five", known, false),                  // not a name
        ("open safari", known, true),
        ("open notes", known, false),                  // "notes helper"
        ("open safari", KnownTargets(apps: ["Safari", "Safari Technology Preview"]), false),
        ("open mail", KnownTargets(elements: ["Mail"]), false),   // the app list is not at hand
        ("menu save as", known, true),
        ("menu file save as", known, true),            // the menu's title in front
        ("menu save", known, false),
        ("menu empty trash", known, false),            // empties: never early
        ("click save", .none, false),                  // no kept read
        ("switch to the youtube tab", known, true),    // names an open tab ("tab" ends the name)
        ("go to the inbox tab", known, true),
        ("switch to the news tab", known, false),      // no such tab
        ("switch to the youtube tab", KnownTargets(elements: ["YouTube"]), false),   // the tabs were not read
        ("type save", known, false),
    ]
    let grammar = CommandGrammar()
    for (phrase, targets, closes) in table {
        let actions = grammar.parse(phrase) ?? []
        #expect(targets.closes(actions) == closes, "\(phrase)")
    }
}
