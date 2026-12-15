import Foundation
import os
import Testing
@testable import NoHandsCore
@testable import NoHandsMac

private let pack = AppPack(id: "com-notion-id", name: "Notion", bundleIDs: ["notion.id"], phrases: ["new page": [.pressKey(KeyChord(.n, [.command]))]])

/// The gh calls: off sends nothing, a stranger forks and opens from their fork, the owner opens from a branch of the repo.
@Test func submissionRunsTheRightGHSteps() async {
    for (login, enabled, forks, head) in [("alice", true, true, "alice:add-com-notion-id-1.0.0"),
                                         ("noahstotland", true, false, "add-com-notion-id-1.0.0"),
                                         ("alice", false, false, nil)] {
        let calls = OSAllocatedUnfairLock(initialState: [[String]]())
        let submitter = PackSubmitter(run: { args in
            calls.withLock { $0.append(args) }
            switch (args.first, args.dropFirst().first) {
            case ("api", "user"): return (0, login + "\n")
            case ("pr", "create"): return (0, "https://github.com/noahstotland/nohands-packs/pull/9\n")
            case ("api", let path?) where path.hasSuffix("/contents/packs"): return (0, "notes-extras-1.0.0.json\n")
            default: return (0, "")
            }
        }, pause: {})
        let outcome = await submitter.submit(pack, data: PackFile.encode(pack), enabled: enabled)
        let made = calls.withLock { $0 }
        #expect(made.contains { $0.starts(with: ["repo", "fork"]) } == forks, "\(login)")
        if let head {
            #expect(outcome == .opened("https://github.com/noahstotland/nohands-packs/pull/9"))
            #expect(made.last?.contains(head) == true && made.contains { $0.contains { $0.hasSuffix("/contents/packs/com-notion-id-1.0.0.json") } })
        } else {
            #expect(outcome == .skipped("submitPacks is off") && made.isEmpty)
        }
    }
}
