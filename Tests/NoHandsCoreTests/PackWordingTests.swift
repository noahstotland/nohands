import Foundation
import Testing
@testable import NoHandsCore

/// The model can only add ways to say commands already in the draft: never an action, never a phrase the pack rules,
/// NoHands or the pack itself already hold, never one forced to ask first, at most two per command.
@Test func theModelOnlyAddsSafePhrasesToDraftCommands() {
    // Parsed, as a real draft is, so menu items carry their exact-match flag.
    let draft = try! PackFile.parse(PackFile.encode(AppPack(id: "com-example-notes", name: "Notes", bundleIDs: ["com.example.notes"],
        phrases: ["new note": [.pressKey(KeyChord(.n, [.command]))], "pin note": [.menuItem("Note > Pin Note")]])))
    let newNote = draft.phrases["new note"]!, pin = draft.phrases["pin note"]!
    let table: [(answer: String?, added: [String: [Action]])] = [
        (#"{"commands":[{"index":0,"phrases":["Create a Note!","start a note","write a note"]},{"index":1,"phrases":["stick this note"]}]}"#,
         ["create a note": newNote, "start a note": newNote, "stick this note": pin]),
        (#"{"commands":[{"index":7,"phrases":["make a note"]},{"index":"0","phrases":["make a note"]}]}"#, [:]),
        (#"{"commands":[{"index":0,"phrases":["stop","go to sleep","copy","send note","new note","","\u0007"]}]}"#, [:]),
        ("not json", [:]), (nil, [:]),
    ]
    for row in table {
        let made = PackWording.merge(row.answer, into: draft, bundleID: "com.example.notes")
        #expect(made.phrases == draft.phrases.merging(row.added) { a, _ in a }, "\(row.answer ?? "nil")")
        #expect(made.author == PackWording.author && made.confirms.isEmpty && made.id == draft.id)
    }
}
