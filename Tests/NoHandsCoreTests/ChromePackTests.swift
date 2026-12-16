import Testing
@testable import NoHandsCore

private let chrome = "com.google.Chrome"

@Test func chromePhrasesRunOnlyInChrome() {
    let grammar = CommandGrammar(), chromeOnly = CommandGrammar(packs: [.chrome])
    for (phrase, expected) in AppPack.chrome.phrases {
        for form in [phrase, "open \(phrase)", "open a \(phrase)", "open the \(phrase)"] {
            #expect(grammar.parse(form, frontmost: chrome) == expected, Comment(rawValue: form))
        }
        // Only the Chrome pack: Safari's own pack shares some chords, which is not a leak.
        for app in ["com.apple.Safari", nil] {
            #expect(chromeOnly.parse(phrase, frontmost: app) != expected, Comment(rawValue: phrase))
        }
    }
}

@Test func chromeKeepsOtherOpenPhrasesAndStop() {
    let grammar = CommandGrammar()
    for phrase in ["open chrome", "open safari", "open file budget", "open the downloads folder", "open my last keynote",
                   "open system settings", "close the other tabs", "tab 3", "stop", "cancel"] {
        #expect(grammar.parse(phrase, frontmost: chrome) == grammar.parse(phrase, frontmost: nil), Comment(rawValue: phrase))
    }
    #expect(grammar.parse("open chrome", frontmost: chrome) == [.openApp("chrome")])
    #expect(grammar.parse("open safari", frontmost: chrome) == [.openApp("safari")])
    for phrase in AppPack.chrome.phrases.keys {
        #expect(!StopWords.isStop(phrase) && !phrase.split(separator: " ").contains("stop"), Comment(rawValue: phrase))
    }
}

/// NH-262: a phrase that names its app is the phrase without the name, not an app, a click or the model's.
@Test func phrasesThatNameTheirApp() {
    let grammar = CommandGrammar()
    let newWindow: [Action] = [.pressKey(KeyChord(.n, [.command]))], closeWindow: [Action] = [.pressKey(KeyChord(.w, [.command, .shift]))]
    let slack = "com.tinyspeck.slackmacgap"
    let rows: [(String, String?, [Action]?)] = [
        ("Open a new Chrome window.", chrome, newWindow), ("new window in chrome", chrome, newWindow),
        ("Close this Chrome window.", chrome, closeWindow), ("close this chrome tab", chrome, [.pressKey(KeyChord(.w, [.command]))]),
        ("Close all these tabs on this Chrome window.", chrome, closeWindow),
        ("close all these chrome tabs on this window", chrome, closeWindow), ("close all tabs", chrome, closeWindow),
        // The app is not in front: it is opened first, and gets its own keys.
        ("Open a new Chrome window.", slack, [.openApp("chrome")] + newWindow),
        ("open a new tab in safari", nil, [.openApp("safari"), .pressKey(KeyChord(.t, [.command]))]),
        ("new vs code window", slack, [.openApp("vs code"), .pressKey(KeyChord(.n, [.command, .shift]))]),
        // Unchanged: the app itself, the user's own words, other tabs, and a name that is no built-in pack.
        ("open chrome", chrome, [.openApp("chrome")]), ("open finder", "com.apple.finder", [.openApp("finder")]),
        ("type new chrome window", chrome, [.typeText("New chrome window")]), ("close all other tabs", chrome, [.closeOtherTabs]),
        ("new notes window", slack, nil), ("close all chrome tabs", slack, nil),
    ]
    for (spoken, app, want) in rows { #expect(grammar.parse(spoken, frontmost: app) == want, "\(spoken) in \(app ?? "none")") }
    // An installed pack's keys are never pressed in an app found by name.
    let installed = AppPack(name: "Notes", bundleIDs: ["com.example.other"], phrases: ["new window": newWindow])
    #expect(CommandGrammar(packs: PackSet(installed: [installed])).parse("new notes window", frontmost: slack) == nil)
}
