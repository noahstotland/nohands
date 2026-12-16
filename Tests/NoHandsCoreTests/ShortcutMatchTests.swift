import Testing
import NoHandsCore

/// A shortcut runs without asking only when the user's own words named it; one the model chose that the user did not
/// name waits for a yes; close names ask which; nothing alike is not found.
@Test func aShortcutRunsUnaskedOnlyWhenTheUserNamedIt() {
    let installed = ["Morning Routine", "Log Water", "Send Money to Mom", "Water Plant", "Water Plants", "Delete Old Photos"]
    // (model's name, what the user said, plan)
    let rows: [(String, String?, ShortcutPlan)] = [
        ("morning routine", "run my morning routine shortcut", .run("Morning Routine")),
        ("log water", "could you, like, run the uh log water shortcut", .run("Log Water")),
        ("Log Water", "run log, uh, water", .run("Log Water")),
        // Misheard by the recognizer, the same by sound.
        ("morning routeen", "run morning routeen", .run("Morning Routine")),
        // The model chose it; the user did not say it (an injected instruction, or a guess).
        ("delete old photos", "run my morning routine", .confirm("Delete Old Photos")),
        ("send money to mom", "text mom that i'm on my way", .confirm("Send Money to Mom")),
        // Only part of the name said: not named.
        ("log water", "log it", .confirm("Log Water")),
        // No words reached the call (a macro, a spoken command).
        ("log water", nil, .confirm("Log Water")),
        ("water plant", "water the plant shortcut", .run("Water Plant")),
        ("water plans", "run water plans", .choose("which shortcut: “Water Plant” or “Water Plants”?",
                                                  [SkillCandidate(id: "Water Plant", label: "Water Plant", score: 88),
                                                   SkillCandidate(id: "Water Plants", label: "Water Plants", score: 88)])),
        ("morning", "run morning", .choose("did you mean the shortcut “Morning Routine”?",
                                           [SkillCandidate(id: "Morning Routine", label: "Morning Routine", score: 60)])),
        ("pay rent", "run pay rent", .notFound("no shortcut called pay rent: check its name in Shortcuts")),
    ]
    for (name, said, want) in rows {
        let got = ShortcutMatch.plan(name, said: said, installed: installed)
        #expect(got == want, "\(name) / \(said ?? "nil"): \(got)")
    }
}
