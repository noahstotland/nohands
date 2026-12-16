import Testing
import Foundation
@testable import NoHandsCore

private func call(_ skill: String, _ fields: [String: Any] = [:]) -> SkillCall {
    try! SkillCall.decode(["skill": skill, "fields": fields])
}

private func grammar(_ phrase: String) -> [Action]? { CommandGrammar().match(phrase)?.actions }

/// The action the model's own JSON decodes to; nil when the decoder refuses it.
private func decoded(_ o: [String: Any]) -> Action? {
    let json = String(data: try! JSONSerialization.data(withJSONObject: ["actions": [o]]), encoding: .utf8)!
    return (try? IntentDecoder.actions(fromPayloadText: json))?.first
}

/// Each adapted skill is the action the grammar (or, where the grammar has no phrase, the decoder) makes for the same
/// request, so one executor path runs both.
@Test func anAdaptedSkillIsTheGrammarsAction() {
    // (skill call, the grammar phrase or decoder action it must equal)
    let rows: [(SkillCall, Action?)] = [
        (call("files.open", ["name": "the tax return pdf"]), grammar("open the tax return pdf")?.first),
        (call("files.open", ["name": "downloads", "kind": "folder"]), grammar("open the downloads folder")?.first),
        (call("files.open", ["name": "my last keynote"]), grammar("open my last keynote")?.first),
        (call("files.open", ["name": "my resume"]), decoded(["kind": "open_file", "text": "resume"])),
        (call("files.open", ["name": "the invoices", "kind": "folder"]), grammar("open the invoices folder")?.first),
        (call("browser.open", ["url": "youtube"]), grammar("open youtube")?.first),
        (call("browser.open", ["url": "weather dot com"]), grammar("open weather.com")?.first),
        (call("browser.open", ["url": "the new york times website"]), grammar("open new york times")?.first),
        (call("browser.search", ["query": "lofi beats", "site": "youtube"]), grammar("search youtube for lofi beats")?.first),
        (call("browser.search", ["query": "cheap flights"]), grammar("search for cheap flights on google")?.first),
        (call("browser.tab_list"), grammar("list tabs")?.first),
        (call("browser.page_text"), decoded(["kind": "read_page"])),
        (call("clipboard.read"), decoded(["kind": "read_clipboard"])),
        (call("clipboard.set", ["text": "meeting id 445 221"]), decoded(["kind": "clipboard_set", "value": "meeting id 445 221"])),
        (call("app.open", ["app": "spotify"]), grammar("open spotify")?.first),
        (call("app.quit", ["app": "zoom"]), decoded(["kind": "close_app", "app_name": "zoom"])),
        (call("files.open", ["name": "the invoices", "kind": "any"]), decoded(["kind": "open_file", "text": "invoices", "option": "any"])),
    ]
    for (c, want) in rows {
        let got = try? SkillActions.adapt(c)?.get()
        #expect(want != nil && got == want, "\(c.name) \(c.strings)")
    }
    #expect(SkillActions.adapt(call("notes.create", ["body": "x", "wording": "literal"])) == nil)
}

/// What the model's own action may not do, a skill may not do either: the same address check refuses the same
/// addresses, a name the file decoder refuses is refused, and a quit the request did not ask for is blocked by the
/// shortcut guard in both forms.
@Test func theSameGuardRefusesTheSameThingFromAGrammarActionOrASkill() {
    for url in ["javascript:alert(1)", "file:///etc/passwd", "ftp://example.com", "data:text/html,hi", "about:blank",
                "example.com", "https://example.com/a?b=c", "youtube", "two words"] {
        let skill = try? SkillActions.adapt(call("browser.open", ["url": url]))?.get()
        #expect(skill == decoded(["kind": "open_url", "url": url]), "\(url)")
    }
    for name in ["../../etc/passwd", "~/secrets", "C:\\x", "budget"] {
        let skill = try? SkillActions.adapt(call("files.open", ["name": name]))?.get()
        #expect(skill == decoded(["kind": "open_file", "text": name]), "\(name)")
    }
    for goal in ["quit zoom", "close slack completely", "get out of keynote", "don't quit zoom", "open zoom", "zoom"] {
        let asAction = ShortcutGuard.blocked([.closeApp("zoom")], goal: goal)
        let asSkill = ShortcutGuard.blocked([.skill(call("app.quit", ["app": "zoom"]))], goal: goal)
        // Blocked in both forms; the skill's line says what to say instead.
        #expect((asAction == nil) == (asSkill == nil) && (asSkill == nil || asSkill == "not quitting zoom: say quit zoom"), "\(goal)")
    }
    #expect(ShortcutGuard.blocked([.skill(call("app.quit", ["app": "zoom"]))], goal: "open zoom") != nil)
    #expect(SkillActions.adapt(call("browser.search", ["query": "x", "site": "my blog"])) == .failure(.unknownSite("my blog")))
}

/// A password manager's copy is never read: concealed or transient content is withheld, anything else is read.
@Test func aConcealedOrTransientClipboardIsWithheld() {
    let rows: [([String], Bool)] = [
        (["public.utf8-plain-text"], false),
        (["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], true),
        (["org.nspasteboard.TransientType", "public.utf8-plain-text"], true),
        (["org.nspasteboard.AutoGeneratedType", "public.utf8-plain-text"], false),
        ([], false),
    ]
    for (types, withheld) in rows { #expect((ClipboardPrivacy.withheld(types: types) != nil) == withheld, "\(types)") }
}

/// Whatever the user said lands in the note as text: no tag, entity or script survives as markup.
@Test func aNoteIsEscapedText() {
    let rows: [(String?, String, String)] = [
        ("Packing", "socks\n\ncharger", "<div><h1>Packing</h1></div><div>socks</div><div><br></div><div>charger</div>"),
        (nil, "<img src=\"https://x.example/p.png\">", "<div>&lt;img src=&quot;https://x.example/p.png&quot;&gt;</div>"),
        ("a</h1><script>x()</script>", "Tom & Jerry's", "<div><h1>a&lt;/h1&gt;&lt;script&gt;x()&lt;/script&gt;</h1></div><div>Tom &amp; Jerry&#39;s</div>"),
        ("two\nlines", "\u{7}bell", "<div><h1>two lines</h1></div><div>bell</div>"),
    ]
    for (title, body, want) in rows { #expect(NotesSkill.html(title: title, body: body) == want) }
    #expect(NotesSkill.effect(call("notes.create", ["body": "x", "wording": "literal"]), folder: nil).container == "Notes")
    #expect(NotesSkill.effect(call("notes.create", ["body": "x", "wording": "literal"]), folder: "NoHands Bench").container == "NoHands Bench")
}

/// The bench reads back only notes made since the run began, oldest first, whatever their text holds.
@Test func theNotesListingKeepsOnlyNewNotes() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let rs = String(NotesSkill.recordSeparator), us = String(NotesSkill.fieldSeparator)
    let out = "-5\(us)Newer\(us)b\nline two\(rs)-3600\(us)Old\(us)a\(rs)-30\(us)Older\(us)c\(rs)-1.2E+9\(us)Ancient\(us)z\(rs)\n"
    let items = NotesSkill.listing(out, folder: "NoHands Bench", now: now, since: now.addingTimeInterval(-60))
    #expect(items.map(\.title) == ["Older", "Newer"])
    #expect(items.last?.text == "b\nline two" && items.allSatisfy { $0.container == "NoHands Bench" })
}
