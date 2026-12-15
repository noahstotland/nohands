import Testing
import Foundation
@testable import NoHandsCore

// NH-191: what the recognizer writes for a command still reaches the command, and a near miss never reaches a
// destructive one.

private let grammar = CommandGrammar()
private func chord(_ k: Key, _ m: Set<Modifier> = []) -> [Action] { [.pressKey(KeyChord(k, m))] }
private func click(_ t: ClickTarget, _ b: MouseButton = .left, _ n: Int = 1) -> [Action] { [.click(t, button: b, count: n)] }

@Test func canonicalFormReachesThePhrase() {
    let table: [(String, [Action], MatchKind)] = [
        ("Right-click.", click(.cursor, .right), .canonical), ("Double-click.", click(.cursor, .left, 2), .canonical),
        ("Fullscreen.", chord(.f, [.command, .control]), .canonical), ("Screen shot.", [.system(.screenshot(.screen))], .canonical),
        ("Back space.", chord(.delete), .canonical), ("Page-down.", chord(.pageDown), .canonical),
        ("Press Command-S.", chord(.s, [.command]), .canonical), ("Command-S", chord(.s, [.command]), .canonical),
        ("command plus s", chord(.s, [.command]), .exact), ("press command plus shift plus z", chord(.z, [.command, .shift]), .exact),
        ("Left click 12", click(.numbered(12)), .canonical), ("un mute", [.volume(.mute(false))], .canonical),
        ("Go full-screen.", chord(.f, [.command, .control]), .approximate(phrase: "full screen")),   // folded, then a near miss
        ("um, click save", click(.element(named: "save")), .exact), ("click uh save", click(.element(named: "save")), .exact),
        ("Okay, go back please.", chord(.leftBracket, [.command]), .exact), ("so next tab thank you", chord(.tab, [.control]), .exact),
        // Kept: a typed payload keeps its hyphen, accent and fillers; a phrase edit keeps a trailing "thanks".
        ("type well-known café um", [.typeText("Well-known café um")], .exact),
        ("Type: café well-known", [.typeText("Café well-known")], .canonical),
        ("click no thanks", click(.element(named: "no thanks")), .exact),
    ]
    for (said, actions, kind) in table {
        let m = grammar.match(said)
        #expect(m?.actions == actions, "\(said)")
        #expect(m?.kind == kind, "\(said)")
    }
    #expect(grammar.match("spell kilo é") == nil)   // a bad letter still fails the whole phrase
    // A trailing "thanks" after an app's typing lead is the channel name, not politeness.
    #expect(grammar.match("jump to thanks", frontmost: "com.tinyspeck.slackmacgap")?.actions.last == .typeText("thanks"))
}

@Test func clickPhrasingReachesTheSameTarget() {
    let table: [(String, [Action]?)] = [
        ("click on save", click(.element(named: "save"))), ("click on the save button", click(.element(named: "save button"))),
        ("click number five", click(.numbered(5))), ("click on 5", click(.numbered(5))), ("click the 5", click(.numbered(5))),
        ("double click on twelve", click(.numbered(12), .left, 2)), ("right click number 3", click(.numbered(3), .right)),
        ("click won", click(.numbered(1))), ("click ate", click(.numbered(8))), ("zoom fore", [.zoomGrid(4)]),
        ("tab tu", [.goToTab(.number(2))]), ("um click the uh the send button", click(.element(named: "send button"))),
        // Unchanged or left alone: a name stays a name, a homophone that is a plausible name stays one, nothing to click.
        ("click the save", click(.element(named: "save"))), ("click to", click(.numbered(2))), ("click free", click(.element(named: "free"))),
        ("click number pad", click(.element(named: "number pad"))), ("click on", nil), ("won", nil), ("ate", nil),
    ]
    for (said, actions) in table { #expect(grammar.parse(said) == actions, "\(said)") }
}

@Test func nearMissesReachTheOneCloseCommand() {
    // One row per recognizer error class; the kind names the phrase that was meant.
    let table: [(String, [Action], String)] = [
        ("next tap", chord(.tab, [.control]), "next tab"),                 // voicing p/b
        ("dark mote", [.system(.appearance(.dark))], "dark mode"),       // voicing t/d
        ("minimise", chord(.m, [.command]), "minimize"),                 // s/z
        ("zoom im", chord(.equal, [.command]), "zoom in"),               // m/n
        ("mission cantrol", [.system(.missionControl)], "mission control"),   // vowel reduction
        ("scrull down", [.scroll(.down, amount: 5)], "scroll down"),     // vowel reduction, pattern phrase
        ("next trac", [.media(.next)], "next track"),                     // final consonant loss
        ("scrolled own", [.scroll(.down, amount: 5)], "scroll down"),    // word boundary shift
        ("rite click", click(.cursor, .right), "right click"),           // homophone
        ("paws", [.media(.pause)], "pause"),                             // homophone
        ("klick 5", click(.numbered(5)), "click 5"),                     // numbered head
        ("clik twelve", click(.numbered(12)), "click twelve"),           // numbered head, final consonant
        ("room 35", [.zoomGrid(35)], "zoom 35"),                         // numbered head
        ("spotlite", chord(.space, [.command]), "spotlight"),            // Command-Space is not a bare Space
        ("hide grit", [.hideOverlay], "hide grid"),                     // the same action as "cancel", which is fine
        ("Select Hall.", chord(.a, [.command]), "select all"),           // NH-214: a weak leading h, after a verbatim lead
    ]
    for (said, actions, phrase) in table {
        let m = grammar.match(said)
        #expect(m?.actions == actions, "\(said)")
        #expect(m?.kind == .approximate(phrase: phrase), "\(said)")
    }
    let finder = grammar.match("icon vew", frontmost: "com.apple.finder")   // the front app's pack is in the set
    #expect(finder?.kind == .approximate(phrase: "icon view"))
}

@Test func nearMissesAreRefusedWhenUnsafeOrUnclear() {
    for said in [
        "tap", "pa",                                        // too short to guess
        "zoom", "show", "click the",                        // left hanging: the rest may still come
        "can you scroll down a bit",                        // a sentence, not a near miss
        "volume up 11", "skip ad",                          // a number is never dropped; a real phrase stays the model's
        "start dictation", "go to sleeve", "hold clique",   // a mode or a held button
        "quick app", "close tap", "lock screem", "empty trast", "delete ward", "forward delet",   // destructive
        "stop doing that", "cansel",                        // a stop, or one sound off one
        "spell hall", "type hall", "go before tall",        // NH-214: a verbatim lead's words are never guessed at
    ] {
        #expect(grammar.match(said)?.kind.isApproximate != true, "\(said)")
    }
    // With a text field focused, "select hall" selects those words: the near miss of "select all" only runs when the
    // exact words did not parse.
    #expect(grammar.match("select hall", textFocused: true)?.actions == [.editText(.selectPhrase("hall"), otherwise: nil)])
    // Closest to an asks-first phrase ("send message"): refused, not passed on to the next closest ("sent messages").
    #expect(grammar.match("sent message", frontmost: "com.apple.mail") == nil)
    // Return sends in Slack (its asks-first "send"): a near miss of "enter" never presses it.
    for said in ["under", "center", "inter", "returns"] {
        #expect(grammar.match(said, frontmost: "com.tinyspeck.slackmacgap")?.kind.isApproximate != true, "\(said)")
    }
    // Hard to undo by another name: a huddle, Terminal's Control-C (its "interrupt"), running the program.
    for (said, app) in [("puddle", "com.tinyspeck.slackmacgap"), ("start hurdle", "com.tinyspeck.slackmacgap"),
                        ("council command", "com.apple.Terminal"), ("star debugging", "com.microsoft.VSCode")] {
        #expect(grammar.match(said, frontmost: app)?.kind.isApproximate != true, "\(said)")
    }
}

/// Every one-letter neighbour (drop, swap, change, insert) of every destructive phrase: no near miss reaches a
/// destructive action or an asks-first phrase.
@Test func noNearMissReachesADestructivePhrase() {
    let destructiveWords: Set<String> = ["close", "quit", "delete", "trash", "send", "clear", "empty", "lock", "interrupt"]
    var phrases: [(String, String?)] = [
        "quit app", "close tab", "close window", "close other tabs", "delete", "forward delete", "delete word", "backspace",
        "cut", "empty trash", "lock screen", "lock computer", "lock mac", "start dictating", "dictation mode", "go to sleep",
        "hold click", "enter", "return", "space",
    ].map { ($0, nil) }
    for pack in AppPacks.all {
        for phrase in pack.phrases.keys where pack.confirms.contains(phrase)
            || !destructiveWords.isDisjoint(with: phrase.split(separator: " ").map(String.init)) {
            phrases.append((phrase, pack.bundleIDs.sorted().first))
        }
    }
    func destructive(_ actions: [Action]) -> Bool {
        ShortcutGuard.blocked(actions, goal: "") != nil || actions.contains { action in
            switch action {
            case .pressKey(let c):
                return [.delete, .forwardDelete, .return].contains(c.key) || (c.key == .space && c.modifiers.isEmpty)
                    || (c.key == .x && c.modifiers.contains(.command))
            case .system(.lockScreen), .system(.emptyTrash), .setMode, .pressMouse, .editText, .closeOtherTabs: return true
            default: return false
            }
        }
    }
    // One letter of each sound class of `PhoneticKey` (vowels, b/p, d/t, g/k, c, v/f, z/s, j, x, m/n, l, r, h/w/y) and a
    // space, so the walk stays fast: a class-mate changes the sound key the same way and the letters by the same count.
    let letters = Array("aebdgcvzjxmlrh ")
    for (phrase, app) in phrases {
        let s = Array(phrase)
        var neighbours: Set<String> = []
        for i in s.indices {
            neighbours.insert(String(s[..<i] + s[(i + 1)...]))
            if i + 1 < s.count { var t = s; t.swapAt(i, i + 1); neighbours.insert(String(t)) }
            for c in letters { var t = s; t[i] = c; neighbours.insert(String(t)) }
        }
        for i in 0...s.count { for c in letters { var t = s; t.insert(c, at: i); neighbours.insert(String(t)) } }
        for said in neighbours {
            guard let m = grammar.match(said, frontmost: app), case .approximate(let near) = m.kind else { continue }
            #expect(!destructive(m.actions) && m.confirm == nil, "\(said) -> \(near) (\(app ?? "global"))")
        }
    }
}

@Test func phoneticKeysJoinConfusableSounds() {
    let same: [(String, String)] = [
        ("tab", "tap"), ("mode", "mote"), ("copy", "gopy"), ("save", "safe"), ("minimize", "minimise"), ("zoom in", "zoon im"),
        ("show desktop", "show desk top"), ("right", "rite"), ("phone", "fone"), ("knock", "nock"), ("click", "klick"),
    ]
    for (a, b) in same { #expect(PhoneticKey.key(a) == PhoneticKey.key(b), "\(a) / \(b)") }
    for (a, b) in [("copy", "cut"), ("undo", "redo"), ("left", "right"), ("play", "pause"), ("zoom in", "zoom out")] {
        #expect(PhoneticKey.key(a) != PhoneticKey.key(b), "\(a) / \(b)")
    }
}

@Test func nearMatchNeedsOneClearWinner() {
    func c(_ phrase: String, _ meaning: String? = nil) -> NearMatch.Candidate<String> {
        NearMatch.Candidate(phrase: phrase, payload: meaning ?? phrase)
    }
    let table: [(String, [NearMatch.Candidate<String>], String?)] = [
        ("mute pound", [c("mute sound"), c("mute round")], nil),                    // two equally close: no winner
        ("mute pound", [c("mute sound", "m"), c("mute round", "m")], "m"),          // same meaning: not rivals
        ("reloat", [c("reload"), c("unmute")], "reload"),                            // one close, one far
        ("cu", [c("cut")], nil),                                                     // under 4 letters
        // NH-214: dropping a word's leading h or closing stop costs half, so it beats a plain edit, but two phrases
        // that are each a weak edit away still tie.
        ("ide app", [c("hide app"), c("side app")], "hide app"),
        ("ide ap", [c("hide app"), c("hide apt")], nil),
    ]
    for (heard, candidates, want) in table {
        #expect(NearMatch.best(heard: heard, among: candidates)?.candidate.payload == want, "\(heard)")
    }
}

// NH-214: a hesitation alone never matches, compounds are joined or split to the phrase table's spelling, and the
// first verb is read in its base form, never into what a near miss may not run.

@Test func hesitationsMatchNothing() {
    let table: [(String, [Action]?)] = [
        ("Hmm.", nil), ("mm", nil), ("Uh-huh.", nil), ("Mm-hmm.", nil), ("mhm", nil), ("huh", nil), ("oh", nil), ("er", nil),
        ("um uh", nil), ("home", chord(.home)), ("right", chord(.right)), ("um home", chord(.home)),
    ]
    for (said, actions) in table {
        #expect(grammar.parse(said) == actions, "\(said)")
        #expect(grammar.parse(said, frontmost: "com.apple.finder") == actions, "\(said) in Finder")
    }
}

@Test func compoundsReachThePhraseJoinedOrSplit() {
    let terminal = "com.apple.Terminal"
    let table: [(String, String?, [Action], MatchKind)] = [
        ("Clear scroll back.", terminal, chord(.k, [.command, .option]), .canonical),   // a pack phrase's compound
        ("press back space", nil, chord(.delete), .canonical), ("skip a head", nil, [.media(.skip(seconds: 10))], .canonical),
        ("show desk top", nil, [.system(.showDesktop)], .canonical), ("lockscreen", nil, [.system(.lockScreen)], .canonical),
        ("Page-up.", nil, chord(.pageUp), .canonical), ("re do", nil, chord(.z, [.command, .shift]), .canonical),
        // Kept: a name that parses as heard, and typed words.
        ("click screen shot", nil, click(.element(named: "screen shot")), .exact),
        ("type back space", nil, [.typeText("Back space")], .exact),
    ]
    for (said, app, actions, kind) in table {
        let m = grammar.match(said, frontmost: app)
        #expect(m?.actions == actions, "\(said)")
        #expect(m?.kind == kind, "\(said)")
    }
}

@Test func inflectedVerbsReachTheirBaseForm() {
    let table: [(String, [Action]?)] = [
        ("Dragged 5 to 12.", [.drag(from: .numbered(5), to: .numbered(12))]),
        ("Skipped ahead 30 seconds.", [.media(.skip(seconds: 30))]), ("Clicked save", click(.element(named: "save"))),
        ("Scrolled down", [.scroll(.down, amount: 5)]), ("Switches to tab 3", [.goToTab(.number(3))]),
        ("Presses command s", chord(.s, [.command])), ("Opened the reports folder", [.openFile(.named("reports", kind: .folder))]),
        ("Clicked no thanks.", click(.element(named: "no thanks"))), ("Okay, scrolled down please", [.scroll(.down, amount: 5)]),
        // Never into what a near miss may not run: a hard word, a mode, typed text, Return; and never out of a stop.
        ("Closed tab.", nil), ("Deleted word.", nil), ("Stopped dictating.", nil), ("Typed hello", nil), ("Pressed enter", nil),
        ("Clicked send", nil), ("cancels", nil), ("Opened the", nil),
        ("Clicked Don't Save.", nil), ("Clicked restart", nil), ("Pressed control d", nil),   // hard to take back by name or chord
    ]
    for (said, actions) in table {
        let m = grammar.match(said)
        #expect(m?.actions == actions, "\(said)")
        if actions != nil { #expect(m?.kind.isApproximate == true, "\(said)") }
    }
}

private extension MatchKind {
    var isApproximate: Bool { if case .approximate = self { true } else { false } }
}
