import Testing
@testable import NoHandsCore

/// P3: every longer form runs what its short phrase runs, and the short phrases still do what they did.
@Test func longerFormsRunWhatTheirShortPhraseRuns() {
    let g = CommandGrammar()
    let before: [String: [Action]] = [
        "tab": [.pressKey(KeyChord(.tab))], "save": [.pressKey(KeyChord(.s, [.command]))], "cut": [.pressKey(KeyChord(.x, [.command]))],
        "up": [.pressKey(KeyChord(.up))], "end": [.pressKey(KeyChord(.end))], "home": [.pressKey(KeyChord(.home))],
        "pause": [.media(.pause)], "mute": [.volume(.mute(true))], "grid": [.showGrid],
        "click": [.click(.cursor, button: .left, count: 1)],
    ]
    #expect(Set(before.keys) == Set(ShortCommandForms.surer.keys))
    for (short, form) in ShortCommandForms.surer {
        #expect(g.parse(short) == before[short], "\(short)")
        #expect(g.parse(form) == before[short], "\(form) for \(short)")
    }
    for (form, short) in ShortCommandForms.added { #expect(ShortCommandForms.surer[short] == form, "\(form) is taught") }
}

/// A longer form collides with nothing: no stop phrase (exact or by sound), no phrase of a built-in pack, no phrase
/// with other actions within near-miss distance either way, and no guarded word.
@Test func longerFormsCollideWithNoOtherPhrase() {
    let packPhrases = PackSet.builtIns.packs.flatMap { $0.phrases.map { ($0.key, $0.value) } }
    let others = CommandGrammar.exact.filter { ShortCommandForms.added[$0.key] == nil }.map { ($0.key, $0.value) } + packPhrases
    for (form, short) in ShortCommandForms.added {
        let actions = CommandGrammar.exact[short]
        #expect(!StopWords.isStop(form, busy: true), "\(form) is no stop")
        #expect(!StopWords.isStop(form + " now", busy: true), "\(form) now is no stop")
        #expect(CommandGrammar.hardWords.isDisjoint(with: form.split(separator: " ").map(String.init)), "\(form)")
        #expect(!packPhrases.contains { $0.0 == form }, "\(form) is a pack phrase")
        let f = NearMatch.Phrase(form)
        for (phrase, other) in others where other != actions {
            let p = NearMatch.Phrase(phrase)
            #expect(NearMatch.score(f, p, .command) == nil && NearMatch.score(p, f, .command) == nil, "\(form) is near \(phrase)")
        }
    }
}

/// The near-miss pass and the router's candidates choose as before for any near miss of an existing phrase: a longer
/// form never wins over another phrase's actions, never blocks a repair, and is never offered to the router.
@Test func longerFormsLeaveExistingRepairsAsTheyWere() {
    let without = CommandGrammar.globalNearCandidates.filter { ShortCommandForms.added[$0.phrase.text] == nil }
    let phrases = CommandGrammar.globalNearCandidates.map(\.phrase.text) + PackSet.builtIns.packs.flatMap { $0.phrases.keys }
    // Each phrase one letter short and one letter long, and the misheard short commands of the speech benchmark.
    let heard = phrases.flatMap { [String($0.dropLast()), $0 + "s"] }
        + ["time", "say", "see", "close tag", "next time", "hide grit", "show grip", "mute sound", "save files", "next fields"]
    for h in heard {
        let with = NearMatch.best(heard: h, among: CommandGrammar.globalNearCandidates)?.candidate.payload
        let before = NearMatch.best(heard: h, among: without)?.candidate.payload
        #expect(with == before || (with != nil && before == nil && ShortCommandForms.added.keys.contains { CommandGrammar.exact[$0] == with }),
                "\(h)")
        #expect(CommandGrammar().routerCandidates(h, frontmost: nil).allSatisfy { ShortCommandForms.added[$0] == nil }, "\(h)")
    }
}

/// The HUD teaches the surer form only when a short phrase ran from other words.
@Test func shortCommandHintOnlyAfterARepair() {
    let cases: [(heard: String, ran: String, hint: String?)] = [
        ("Time.", "tab", "say \"next field\" for a surer match"),
        ("Say.", "save", "say \"save file\" for a surer match"),
        ("Hide grit", "grid", "say \"show grid\" for a surer match"),
        ("Save.", "save", nil),             // heard as said
        ("save file", "save", nil),         // already the longer form
        ("Close tag.", "close tab", nil),   // no longer form
        ("", "tab", nil),
    ]
    for c in cases { #expect(ShortCommandForms.hint(heard: c.heard, ranAs: c.ran) == c.hint, "\(c.heard)") }
}
