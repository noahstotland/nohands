import Testing
import Foundation
@testable import NoHandsCore

private let cmdT: [Action] = [.pressKey(KeyChord(.t, [.command]))]
private let cmdShiftT: [Action] = [.pressKey(KeyChord(.t, [.command, .shift]))]
private let chrome = AppPack(name: "Chrome", bundleIDs: ["com.google.Chrome", "com.google.Chrome.beta"], phrases: [
    "new tab": cmdShiftT,                       // overrides the global phrase for Chrome only
    "bookmark this page": [.menuItem("Bookmark This Tab…")],
    "downloads": [.menuItem("Downloads")],
])
private let packed = CommandGrammar(packs: [chrome])

@Test func packPhraseRunsOnlyInItsApp() {
    let cases: [(String, String?, [Action]?)] = [
        ("bookmark this page", "com.google.Chrome", [.menuItem("Bookmark This Tab…")]),
        ("bookmark this page", "com.google.Chrome.beta", [.menuItem("Bookmark This Tab…")]),
        ("bookmark this page", "com.apple.Safari", nil),
        ("bookmark this page", nil, nil),
        ("new tab", "com.google.Chrome", cmdShiftT),       // pack overrides the global phrase there
        ("new tab", "com.apple.Safari", cmdT),             // and nowhere else
        ("new tab", nil, cmdT),
        ("go to sleep", "com.google.Chrome", [.setMode(.sleep)]),
    ]
    for (phrase, app, expected) in cases {
        #expect(packed.parse(phrase, frontmost: app) == expected, "\(phrase) in \(app ?? "no app")")
    }
}

@Test func leadWordsReachTheSameEntry() {
    // "open"/"go to"/an article are dropped before the pack lookup.
    // ("go to the new tab" is the tab that just opened since NH-235, with the pack's key as its fallback.)
    for phrase in ["new tab", "open a new tab", "go to a new tab", "open new tab"] {
        #expect(packed.parse(phrase, frontmost: "com.google.Chrome") == cmdShiftT, Comment(rawValue: phrase))
    }
    #expect(packed.parse("open the downloads", frontmost: "com.google.Chrome") == [.menuItem("Downloads")])
    // No pack in front: "open <global phrase>" is that phrase, an unknown app is still opened, "go to" keeps its meaning.
    #expect(g.parse("open a new tab") == cmdT)
    #expect(g.parse("open notes") == [.openApp("notes")])
    #expect(g.parse("open home") == [.openApp("home")])
    #expect(g.parse("go to a new tab") == [.pressKey(KeyChord(.l, [.command])), .typeText("a new tab"), .pressKey(KeyChord(.return))])
    #expect(packed.parse("go to the new tab", frontmost: "com.google.Chrome") == [.goToTab(.newest(orElse: KeyChord(.t, [.command, .shift])))])
    #expect(g.parse("go to youtube") == [.openURL(URL(string: "https://www.youtube.com")!, app: nil)])
}

@Test func menuWordsBecomeAMenuItem() {
    #expect(g.parse("menu Save As…") == [.menuItem("Save As…")])
    #expect(g.parse("menu bookmark this tab") == [.menuItem("bookmark this tab")])
    #expect(g.parse("menu") == nil)
}

@Test func stopNeverMatchesAPack() {
    let hostile = CommandGrammar(packs: [AppPack(name: "X", bundleIDs: ["x"], phrases: ["stop": cmdT, "cancel": cmdT])])
    #expect(hostile.parse("stop", frontmost: "x") == nil)
    #expect(hostile.parse("Cancel.", frontmost: "x") == g.parse("cancel"))   // the global phrase, not the pack's
}

@Test func shippedPacksAreWellFormed() {
    for pack in AppPacks.all {
        #expect(!pack.bundleIDs.isEmpty, Comment(rawValue: pack.name))
        for (phrase, actions) in pack.phrases {
            #expect(!actions.isEmpty, "\(pack.name): \(phrase)")
            #expect(!StopWords.isStop(phrase), "\(pack.name): \(phrase) is a stop word")
            #expect(CommandGrammar.normalize(phrase).joined(separator: " ") == phrase, "\(pack.name): \(phrase) is not normalized")
        }
        for (lead, actions) in pack.typingLeads {
            #expect(!actions.isEmpty && !lead.isEmpty, "\(pack.name): lead \(lead)")
            #expect(!StopWords.isStop(lead), "\(pack.name): lead \(lead) is a stop word")
            #expect(CommandGrammar.normalize(lead).joined(separator: " ") == lead, "\(pack.name): lead \(lead) is not normalized")
            #expect(pack.phrases[lead] == nil, "\(pack.name): lead \(lead) is also an exact phrase")
        }
    }
}
