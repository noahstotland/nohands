import Foundation
import Testing
@testable import NoHandsCore

/// A made pack is sent only with the switch on and gh ready, and never when the registry repo or an open pull request has it.
@Test func aPackIsSentOnlyWhenNothingHasItYet() {
    let pack = AppPack(id: "com-notion-id", name: "Notion", bundleIDs: ["notion.id"], phrases: [:])
    let table: [(on: Bool, gh: Bool, files: [String], titles: [String], sent: Bool)] = [
        (true, true, ["notes-extras-1.0.0.json", "com-notion-id-extra-1.0.0.json", "com-notion-id.md"], ["Add Notes pack (notes-extras)"], true),
        (false, true, [], [], false),
        (true, false, [], [], false),
        (true, true, ["com-notion-id-2.1.json"], [], false),
        (true, true, [], ["Add Notion pack (com-notion-id)"], false),
    ]
    for row in table {
        let reason = PackSubmission.skipReason(enabled: row.on, ghReady: row.gh, repoFiles: row.files, openTitles: row.titles, pack: pack)
        #expect((reason == nil) == row.sent, "\(row)")
    }
}
