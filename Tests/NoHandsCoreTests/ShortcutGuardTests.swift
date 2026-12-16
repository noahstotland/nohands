import Testing
import Foundation
@testable import NoHandsCore

@Test func commandWBlockedWhenGoalDoesNotAskToClose() {
    let msg = ShortcutGuard.blocked([.pressKey(KeyChord(.w, [.command])), .typeText("x")], goal: "open the latest video")
    #expect(msg == "blocked: command-w not allowed for this request")
    #expect(ShortcutGuard.blocked([.pressKey(KeyChord(.w, [.command, .shift]))], goal: "open the latest video") != nil)
    #expect(ShortcutGuard.blocked([.pressKey(KeyChord(.q, [.command]))], goal: "play music") == "blocked: command-q not allowed for this request")
}

@Test func closeOrQuitGoalsAllowTheChord() {
    #expect(ShortcutGuard.blocked([.pressKey(KeyChord(.w, [.command]))], goal: "close this tab") == nil)
    #expect(ShortcutGuard.blocked([.openApp("Spotify"), .pressKey(KeyChord(.q, [.command]))], goal: "Quit Spotify.") == nil)
    #expect(ShortcutGuard.blocked([.pressKey(KeyChord(.q, [.command]))], goal: "shut down slack") == nil)
}

@Test func plainWAndOtherChordsAreAllowed() {
    #expect(ShortcutGuard.blocked([.pressKey(KeyChord(.w, []))], goal: "open the latest video") == nil)
    #expect(ShortcutGuard.blocked([.pressKey(KeyChord(.l, [.command])), .typeText("w")], goal: "open the latest video") == nil)
    #expect(ShortcutGuard.blocked([], goal: "x") == nil)
}

@Test func guardMatchesWholeWordsPerKey() {
    let cmdQ: [Action] = [.pressKey(KeyChord(.q, [.command]))], cmdW: [Action] = [.pressKey(KeyChord(.w, [.command]))]
    #expect(ShortcutGuard.blocked(cmdQ, goal: "scroll down quite a bit") != nil)
    #expect(ShortcutGuard.blocked(cmdW, goal: "open the closet photos") != nil)
    #expect(ShortcutGuard.blocked(cmdW, goal: "closing the tab") == nil)
    #expect(ShortcutGuard.blocked(cmdQ, goal: "close this tab") == "blocked: command-q not allowed for this request")
    #expect(ShortcutGuard.blocked(cmdW, goal: "quit Spotify") == "blocked: command-w not allowed for this request")
    #expect(ShortcutGuard.blocked(cmdQ, goal: "exit the app") == nil)
}

@Test func closeAppBlockedUnlessGoalAsksToQuitOrClose() {
    #expect(ShortcutGuard.blocked([.closeApp("Slack")], goal: "open slack") == "blocked: close_app not allowed for this request")
    #expect(ShortcutGuard.blocked([.closeApp("Slack")], goal: "quit slack") == nil)
    #expect(ShortcutGuard.blocked([.closeApp("Slack")], goal: "close slack") == nil)
    #expect(ShortcutGuard.blocked([.closeApp("Slack")], goal: "shut down slack") == nil)
    #expect(ShortcutGuard.blocked([.closeApp("Slack")], goal: "the closet app") != nil)
    #expect(ShortcutGuard.blocked([.windowAction(.minimize, app: "Slack", title: nil)], goal: "hide it") == nil)
}

@Test func menuItemsThatCloseOrQuitNeedTheGoalToAskLikeTheChords() {
    // (title, goal, blocked)
    let cases: [(String, String, Bool)] = [
        ("Quit Google Chrome", "play music", true), ("File > Close Window", "open the latest video", true),
        ("Close Tab", "close this tab", false), ("Quit Spotify", "quit spotify", false),
        ("Bookmark This Tab…", "open the latest video", false),
        ("File>Close Window", "open the latest video", true), ("Safari>Quit Safari", "play music", true),
        ("Close…", "play music", true), ("Exit Full Screen", "watch it small", false),
        ("Reopen Closed Tab", "open the latest video", false),
    ]
    for (title, goal, blocked) in cases {
        #expect((ShortcutGuard.blocked([.menuItem(title)], goal: goal) != nil) == blocked, Comment(rawValue: title))
    }
}

@Test func aNegatedQuitOrCloseWordAllowsNothing() {
    let cmdQ: [Action] = [.pressKey(KeyChord(.q, [.command]))], cmdW: [Action] = [.pressKey(KeyChord(.w, [.command]))]
    // (actions, goal, blocked)
    let cases: [([Action], String, Bool)] = [
        (cmdQ, "don't quit Safari", true), (cmdW, "never close this", true), ([.closeApp("Safari")], "don't quit", true),
        ([.menuItem("Close Window")], "don't close it", true),
        (cmdQ, "quit Safari", false), (cmdW, "close this tab", false), (cmdQ, "don't save, just quit", false),
    ]
    for (actions, goal, blocked) in cases { #expect((ShortcutGuard.blocked(actions, goal: goal) != nil) == blocked, Comment(rawValue: goal)) }
    #expect(!ShortcutGuard.allowsClose(goal: "don't close the tabs") && ShortcutGuard.allowsClose(goal: "close the tabs"))
}

@Test func menuBarClickInFollowsTheMenuItemRules() {
    let cases: [(name: String, goal: String, blocked: Bool)] = [
        ("Quit Safari", "open the latest video", true),
        ("Quit Safari", "don't quit Safari", true),
        ("Quit Safari", "quit Safari", false),
        ("File>Close Window", "open the latest video", true),
        ("Close Window", "close this window", false),
        ("Shut Down", "shut down the mac", true),
        ("Force Quit", "force quit", true),
        ("Apple > Restart", "restart", true),
        ("Log Out Noah…", "log out", true),
        ("Sаve", "save it", true),   // Cyrillic а
        ("Save", "open the latest video", false),
    ]
    for c in cases {
        #expect((ShortcutGuard.blocked([.clickIn(.menubar, name: c.name)], goal: c.goal) != nil) == c.blocked, "\(c.name) / \(c.goal)")
    }
    #expect(ShortcutGuard.blocked([.clickIn(.dock, name: "Quit")], goal: "open the latest video") == nil)
}

// NH-210: chords that send, submit, delete or empty the Trash wait for the goal's verb or a spoken yes, like their button.

private let finder = "com.apple.finder", mail = "com.apple.mail", slack = "com.tinyspeck.slackmacgap"

@Test func everyGuardedChordWaitsForItsVerb() {
    // The chords the ticket names, each in an app where it sends or deletes, with the verb asked about.
    let named: [(KeyChord, String, String)] = [
        (KeyChord(.d, [.command, .shift]), mail, "send"), (KeyChord(.return, [.command]), slack, "send"),
        (KeyChord(.return, [.control]), "com.google.Chrome", "send"), (KeyChord(.delete, [.command]), finder, "delete"),
        (KeyChord(.delete, [.command, .shift]), finder, "empty trash"), (KeyChord(.delete, [.command, .option, .shift]), finder, "empty trash"),
        (KeyChord(.delete, [.command, .option]), finder, "delete"),
    ]
    for (chord, app, verb) in named {
        #expect(IrreversibleGuard.held([.pressKey(chord)], labels: [:], goal: "tidy up", app: app) == verb, "\(chord) in \(app)")
    }
    // Every row: held without its word (also with fn, and when the app is unknown), allowed by each of its verbs, held
    // after a negation, free in an app it does not apply to; its menu form follows the same rule.
    for row in ShortcutGuard.guardedChords {
        let app = row.apps?.sorted().first, verb = row.verbs[0]
        func held(_ actions: [Action], _ goal: String, in app: String?) -> String? {
            IrreversibleGuard.held(actions, labels: [:], goal: goal, app: app)
        }
        let press: [Action] = [.pressKey(row.chord)]
        let fn: [Action] = [.pressKey(KeyChord(row.chord.key == .delete ? .forwardDelete : row.chord.key, row.chord.modifiers.union([.function])))]
        let why = "\(row.chord)"
        #expect(held(press, "tidy up", in: app) == verb && held(fn, "tidy up", in: app) == verb && held(press, "tidy up", in: nil) == verb, "\(why)")
        for allowed in row.verbs { #expect(held(press, "\(allowed) it now", in: app) == nil, "\(why) / \(allowed)") }
        #expect(held(press, "don't \(verb) it", in: app) == verb, "\(why)")
        if row.apps != nil { #expect(held(press, "tidy up", in: "com.example.editor") == nil, "\(why)") }
        if let menu = row.menuTitle {
            #expect(held([.menuItem("File > \(menu)")], "tidy up", in: app) == verb && held([.menuItem("\(menu)")], "\(verb) it", in: app) == nil)
            #expect(held([.clickIn(.menubar, name: "File>Trash")], "tidy up", in: app) == verb, "\(why) menu")
        }
    }
    // Other chords and modifiers stay free; one yes still covers exactly the verbs asked about.
    #expect(IrreversibleGuard.held([.pressKey(KeyChord(.d, [.command]))], labels: [:], goal: "tidy up", app: mail) == nil)
    #expect(IrreversibleGuard.held([.pressKey(KeyChord(.return, [.command, .shift]))], labels: [:], goal: "tidy up", app: slack) == nil)
    #expect(IrreversibleGuard.held([.pressKey(KeyChord(.delete, [.command])), .pressKey(KeyChord(.d, [.command, .shift]))],
                                   labels: [:], goal: "tidy up", app: mail) == "delete and send")
    // A step that may bring another app forward first is judged in that app, or in an unknown one (every row applies).
    let emptyTrash = Action.pressKey(KeyChord(.delete, [.command, .option, .shift]))
    #expect(IrreversibleGuard.held([.openApp("Finder"), emptyTrash], labels: [:], goal: "find my tax PDF", app: "com.apple.Safari") == "empty trash")
    let grid = OverlayState.grid(GridModel(bounds: CGRect(x: 0, y: 0, width: 100, height: 100), columns: 1, rows: 1))
    // (actions, overlay, the verbs asked about): a point or grid click, command-H, Spotlight (whose typed Return may be Send)
    let switches: [([Action], OverlayState, String)] = [
        ([.click(.point(.zero), button: .left, count: 1), emptyTrash], .none, "empty trash"),
        ([.click(.numbered(1), button: .left, count: 1), emptyTrash], grid, "empty trash"),
        // a point click on a background window's element may land on another app's window above it
        ([.click(.point(CGPoint(x: 5, y: 5)), button: .left, count: 1), emptyTrash], .none, "empty trash"),
        ([.pressKey(KeyChord(.h, [.command])), emptyTrash], .none, "empty trash"),
        ([.pressKey(KeyChord(.space, [.command])), .typeText("Finder\n"), emptyTrash], .none, "send and empty trash"),
        ([.pressKey(KeyChord(.space, [.option])), .typeText("Finder\n"), emptyTrash], .none, "send and empty trash"),   // a launcher
        // a menu item or point click might switch apps (every chord row applies) but does not make a Return Send
        ([.menuItem("File > Export"), .typeText("report\n"), emptyTrash], .none, "empty trash"),
    ]
    let background = [1: UIElementInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 50, height: 50), title: "Page", role: "AXGroup",
                                       surface: .otherWindow)]
    for (actions, overlay, expected) in switches {
        #expect(IrreversibleGuard.held(actions, labels: background, goal: "tidy up", overlay: overlay, app: "com.apple.Safari") == expected,
                "\(actions)")
    }
}

@Test func returnInAComposeFieldPressesItsSendButton() {
    func field(_ title: String = "Message", role: String = "AXTextArea", focused: Bool = true) -> UIElementInfo {
        UIElementInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 300, height: 40), title: title, role: role, states: focused ? ["focused"] : [])
    }
    let send = UIElementInfo(id: 2, frame: CGRect(x: 310, y: 0, width: 60, height: 40), title: "Send", role: "AXButton")
    let farSend = UIElementInfo(id: 2, frame: CGRect(x: 0, y: 500, width: 60, height: 40), title: "Send", role: "AXButton")
    let ret: [Action] = [.pressKey(KeyChord(.return))]
    // (actions, labels, app, goal, the verb asked about or nil)
    let table: [([Action], [Int: UIElementInfo], String?, String, String?)] = [
        (ret, [1: field(), 2: send], nil, "reply to Anna", "send"),
        (ret, [1: field(), 2: send], nil, "send Anna a reply", nil),
        (ret, [1: field(), 2: send], nil, "reply to Anna but don't send it", "send"),
        (ret, [1: field(role: "textfield"), 2: send], nil, "reply to Anna", "send"),   // agent-desktop roles
        (ret, [1: field(), 2: farSend], nil, "reply to Anna", nil),
        (ret, [1: field()], slack, "reply to Anna", "send"),                            // a chat app's field sends on Return
        (ret, [1: field()], nil, "reply to Anna", nil),
        (ret, [1: field("Search"), 2: send], slack, "reply to Anna", nil),
        ([.pressKey(KeyChord(.return, [.shift]))], [1: field(), 2: send], slack, "reply to Anna", nil),
        // focus the step gave the field: a click on it, or typing into it
        ([.click(.label(1), button: .left, count: 1), .typeText("hi")] + ret, [1: field(focused: false), 2: send], nil, "reply to Anna", "send"),
        ([.typeInto(.label(1), "hi")] + ret, [1: field(focused: false), 2: send], nil, "reply to Anna", "send"),
        ([.typeText("hi")] + ret, [1: field(focused: false), 2: send], nil, "reply to Anna", nil),
        // a line break in typed text is a Return
        ([.click(.label(1), button: .left, count: 1), .typeText("hi\n")], [1: field(focused: false), 2: send], nil, "reply to Anna", "send"),
        ([.typeInto(.label(1), "hi\r")], [1: field(focused: false)], slack, "reply to Anna", "send"),
        ([.typeText("hi\n")], [:], slack, "reply to Anna", "send"),                     // focus unknown in a chat app
        ([.typeText("hi\u{3}")], [:], slack, "reply to Anna", "send"),                  // U+0003 is Enter
        // a click by point, cursor or grid cell focuses the field it lands on
        ([.click(.point(CGPoint(x: 10, y: 10)), button: .left, count: 1), .typeText("hi")] + ret, [1: field(focused: false), 2: send],
         nil, "reply to Anna", "send"),
        ([.moveCursor(.point(CGPoint(x: 10, y: 10))), .click(.cursor, button: .left, count: 1)] + ret, [1: field(focused: false), 2: send],
         nil, "reply to Anna", "send"),
        // a field in a background window of the same app: the click brings it forward with the cursor in it
        ([.click(.point(CGPoint(x: 10, y: 10)), button: .left, count: 1), .typeText("hi")] + ret,
         [1: UIElementInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 300, height: 40), title: "Message", role: "AXTextArea", surface: .otherWindow),
          2: send], "com.google.Chrome", "reply to Anna", "send"),
        ([.click(.point(CGPoint(x: 10, y: 10)), button: .left, count: 1), .typeText("hi")] + ret,
         [1: UIElementInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 300, height: 40), title: "Message", role: "AXTextArea", surface: .otherWindow)],
         slack, "check Slack", "send"),
        ([.menuItem("View > Threads"), .click(.label(1), button: .left, count: 1), .typeText("hi")] + ret, [1: field(focused: false)],
         slack, "check Slack", "send"),
        // a click on nothing listed (a title bar) leaves the cursor in the field
        ([.click(.label(1), button: .left, count: 1), .click(.point(CGPoint(x: 900, y: 900)), button: .left, count: 1), .typeText("hi")] + ret,
         [1: field(focused: false), 2: send], "com.google.Chrome", "reply to Anna", "send"),
        ([.click(.point(CGPoint(x: 900, y: 900)), button: .left, count: 1)] + ret, [1: field(), 2: send], "com.google.Chrome", "reply to Anna", "send"),
        // in a chat app, a possible switch with focus on a row (not a field) may have put the cursor in a message box
        ([.menuItem("View > Threads")] + ret, [5: UIElementInfo(id: 5, frame: .zero, title: "general", role: "AXRow", states: ["focused"])],
         slack, "check Slack", "send"),
        // in a chat app a focused button in the snapshot does not hide Send
        (ret, [1: field(focused: false), 3: UIElementInfo(id: 3, frame: .zero, title: "Options", role: "AXButton", states: ["focused"])],
         slack, "reply to Anna", "send"),
        // after a step brings another app forward, the old screen's focus no longer counts
        ([.openApp("Slack"), .typeText("hi")] + ret, [1: field(focused: false)], "com.apple.Safari", "reply to Anna", "send"),
        ([.openApp("Safari"), .typeText("x.com")] + ret, [1: field(), 2: send], slack, "reply to Anna", nil),
        // an adapted skill is judged as its action (`app.open` as `open_app`)
        ([.skill(SkillCall(name: "app.open", fields: ["app": .text("Slack")])), .typeText("hi")] + ret, [1: field(focused: false)],
         "com.apple.Safari", "reply to Anna", "send"),
        ([.skill(SkillCall(name: "app.open", fields: ["app": .text("Safari")])), .typeText("x.com")] + ret, [1: field(), 2: send],
         slack, "reply to Anna", nil),
        ([.clickIn(.dock, name: "Slack"), .typeText("hi\n")], [:], "com.apple.Safari", "check Slack", "send"),
        ([.windowAction(.focus, app: "Slack", title: nil), .typeText("hi\n")], [:], "com.apple.Safari", "check Slack", "send"),
        ([.closeApp("Safari"), .typeText("hi\n")], [:], "com.apple.Safari", "quit Safari", "send"),   // whatever is behind it
        ([.openURL(URL(string: "https://example.com")!, app: nil)] + ret, [:], "com.apple.Safari", "check it", "send"),   // app unknown
        // the element typed into is still checked by its own name, and a focused button still counts after a switch
        ([.typeInto(.named("Delete"), "hi\n")], [1: field(), 2: send, 3: UIElementInfo(id: 3, frame: .zero, title: "Delete", role: "AXButton")],
         nil, "send Anna hi", "delete"),
        ([.click(.point(.zero), button: .left, count: 1), .pressKey(KeyChord(.space))],
         [3: UIElementInfo(id: 3, frame: .zero, title: "Delete", role: "AXButton", states: ["focused"])], nil, "tidy up", "delete"),
    ]
    for (actions, labels, app, goal, expected) in table {
        #expect(IrreversibleGuard.held(actions, labels: labels, goal: goal, app: app) == expected, "\(actions) / \(goal)")
    }
}

@Test func packsAddGuardedChordsButCannotRemoveOne() {
    let trash = Action.pressKey(KeyChord(.delete, [.command])), fax = Action.pressKey(KeyChord(.s, [.command, .shift]))
    // A pack that maps a guarded chord to a quiet phrase leaves the chord guarded.
    let quiet = AppPack(id: "quiet", name: "Q", bundleIDs: [finder], phrases: ["tidy": [trash]])
    #expect(IrreversibleGuard.held([trash], labels: [:], goal: "tidy", app: finder, packs: PackSet([quiet])) == "delete")
    // A chord a pack marks as asking first, behind a phrase naming a guarded verb, is guarded in its apps only.
    let faxer = AppPack(id: "faxer", name: "F", bundleIDs: ["com.example.fax"], phrases: ["send fax": [fax], "tidy": [fax]],
                        confirms: ["send fax"])
    let packs = PackSet(installed: [faxer])
    // (app, goal, the verb asked about or nil)
    let table: [(String?, String, String?)] = [
        ("com.example.fax", "tidy up", "send"), ("com.example.fax", "send the fax", nil), (nil, "tidy up", "send"),
        ("com.example.other", "tidy up", nil),
    ]
    for (app, goal, expected) in table {
        #expect(IrreversibleGuard.held([fax], labels: [:], goal: goal, app: app, packs: packs) == expected, "\(String(describing: app)) / \(goal)")
    }
    // A marked phrase that names no guarded verb adds nothing.
    let tidy = AppPack(id: "tidy", name: "T", bundleIDs: ["com.example.fax"], phrases: ["tidy": [fax]], confirms: ["tidy"])
    #expect(PackSet([tidy]).guardedChords.isEmpty)
}
