import Testing
import Foundation
import NoHandsCore
@testable import NoHandsMac

actor FakeShortcuts: ShortcutsApp {
    let installed: [String]?
    let outcome: ChildResult
    var ran: [String] = []
    init(_ installed: [String]?, outcome: ChildResult = .exited(0, "")) { self.installed = installed; self.outcome = outcome }
    func list() async -> [String]? { installed }
    func run(_ name: String, deadline: Duration) async -> ChildResult { ran.append(name); return outcome }
}

/// Through `SkillRunner`: a shortcut the user named runs at once by its exact name; one they did not name waits for a
/// yes naming it, and with nobody to ask it is refused; close names, a failed list and a timeout run nothing more.
@MainActor @Test func aShortcutTheUserDidNotNameWaitsForAYesNamingIt() async throws {
    let installed = ["Morning Routine", "Delete Old Photos", "Water Plant", "Water Plants"]
    let call = { (name: String) in
        try SkillCall.decode(["skill": "shortcuts.run", "fields": ["name": name]])
    }
    // (name, model's name, said, consent, installed, run outcome, what ran, result line, what was asked)
    let rows: [(String, String, String?, FakeConsent?, [String]?, ChildResult, [String], String, [String])] = [
        ("named", "morning routine", "run my morning routine", nil, installed, .exited(0, ""), ["Morning Routine"],
         "ran Morning Routine", []),
        ("not named, yes", "delete old photos", "run my morning routine", FakeConsent(yes: true), installed, .exited(0, ""),
         ["Delete Old Photos"], "ran Delete Old Photos", ["yes? run the shortcut “Delete Old Photos”"]),
        ("not named, no", "delete old photos", "run my morning routine", FakeConsent(yes: false), installed, .exited(0, ""), [],
         "stopped: run the shortcut “Delete Old Photos” not confirmed", ["yes? run the shortcut “Delete Old Photos”"]),
        ("not named, nobody to ask", "delete old photos", nil, nil, installed, .exited(0, ""), [], SkillRunner.cannotAskLine, []),
        ("close names", "water plans", "run water plans", FakeConsent(), installed, .exited(0, ""), [],
         "which shortcut: “Water Plant” or “Water Plants”?", []),
        ("list unreadable", "morning routine", "run morning routine", nil, nil, .exited(0, ""), [], ShortcutsRun.listFailedLine, []),
        ("timeout", "morning routine", "run morning routine", nil, installed, .timedOut, ["Morning Routine"],
         "Morning Routine didn't finish in 30 s", []),
        ("failed", "morning routine", "run morning routine", nil, installed, .exited(1, "boom"), ["Morning Routine"],
         "the shortcut Morning Routine failed", []),
    ]
    for (name, heard, said, consent, list, outcome, ran, line, asked) in rows {
        let app = FakeShortcuts(list, outcome: outcome)
        let runner = SkillRunner(registry: SkillRegistry([ShortcutsRun(app: app)]), grants: FakeGrants())
        let result = await runner.run(try call(heard), consent: consent, said: said)
        #expect(result.line == line, "\(name)")
        #expect(await app.ran == ran, "\(name)")
        #expect((consent?.asked ?? []) == asked, "\(name)")
    }
    #expect(ShortcutsRun.names("Morning Routine\n\n  \nLog Water\n") == ["Morning Routine", "Log Water"])
}
