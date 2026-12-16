import Testing
import Foundation
import NoHandsCore
@testable import NoHandsMac

private final class FakeNotes: NotesApp, @unchecked Sendable {
    var made: [(html: String, folder: String?)] = []
    var result: ChildResult = .exited(0, "made")
    func create(html: String, folder: String?) async -> ChildResult { made.append((html, folder)); return result }
    func list(folder: String) async -> ChildResult { .exited(0, "") }
}

private let hostile = [
    "-e",
    "\" & (do shell script \"id\") & \"",
    "end tell\ntell application \"Finder\" to delete every file\n--",
    "<script>alert(1)</script><img src=\"https://x.example/t.png\">",
]

private func note(_ title: String?, _ body: String) -> SkillCall {
    var fields: [String: Any] = ["body": body, "wording": "literal"]
    if let title { fields["title"] = title }
    return try! SkillCall.decode(["skill": "notes.create", "fields": fields])
}

/// The note goes to the folder the executor was given (the bench's scratch folder) or the default one, its effect names
/// that folder, and a hostile title or body reaches Notes only as escaped HTML.
@MainActor @Test func aNoteIsMadeInItsFolderFromEscapedText() async {
    for (folder, title, body) in [(nil, "Packing", "socks")] + hostile.map { ("NoHands Bench", $0, $0) } {
        let app = FakeNotes()
        let skill = NotesCreate(app: app, folder: folder)
        let runner = SkillRunner(registry: SkillRegistry([skill]), grants: FakeGrants())
        let result = await runner.run(note(title, body), consent: nil)
        #expect(result == .done(NotesSkill.madeLine(folder ?? "Notes")))
        #expect(app.made.map(\.folder) == [folder])
        #expect(app.made.first?.html == NotesSkill.html(title: title, body: body))
        #expect(!(app.made.first?.html ?? "<").contains("<script") && !(app.made.first?.html ?? "").contains("<img"))
        #expect(skill.effect(of: note(title, body))?.container == folder ?? "Notes")
    }
    let app = FakeNotes()
    app.result = .exited(1, "execution error: no folder (\(NotesSkill.noFolderCode))")
    let runner = SkillRunner(registry: SkillRegistry([NotesCreate(app: app, folder: "NoHands Bench")]), grants: FakeGrants())
    #expect(await runner.run(note(nil, "x"), consent: nil) == .failed(NotesSkill.noFolderLine("NoHands Bench")))
}

/// The real osascript, with a script that only echoes its arguments: the folder and the note arrive as arguments,
/// never as script. Needs no grant (the script talks to no app).
@Test func notesScriptsGetValuesAsData() async {
    let echo = "on run argv\nreturn ((count of argv) as text) & \"|\" & item 1 of argv & \"|\" & item 2 of argv\nend run"
    for text in hostile {
        let got = await ChildProcess.run("/usr/bin/osascript", MacNotesApp.arguments(echo, [text, text]), deadline: .seconds(10))
        #expect(got == .exited(0, "2|\(text)|\(text)\n"), "\(text)")
    }
}
