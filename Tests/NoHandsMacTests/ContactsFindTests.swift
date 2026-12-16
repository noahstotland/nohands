import Testing
import Foundation
import NoHandsCore
@testable import NoHandsMac

private struct FakeBook: ContactReading {
    var records: [ContactRecord]
    var fails = false
    struct Denied: Error {}
    func contacts() async throws -> [ContactRecord] { if fails { throw Denied() }; return records }
}

/// The executor through `SkillRunner`: the Contacts grant first, then candidates with their handles, a choice when two
/// are close, none, and a read error that says what to do.
@MainActor @Test func contactsFindReturnsCandidatesAChoiceOrNone() async {
    let mobile = SkillHandle(.phone, "+1 555 0100", label: "mobile")
    let work = SkillHandle(.email, "emily@example.com", label: "work")
    let records = [
        ContactRecord(id: "e1", givenName: "Emily", familyName: "Chen", handles: [mobile, work]),
        ContactRecord(id: "e2", givenName: "Emily", familyName: "Benchley"),
        ContactRecord(id: "s1", givenName: "Siobhan", familyName: "Kelly"),
    ]
    func find(_ name: String) -> SkillCall { try! SkillCall.decode(["skill": "contacts.find", "fields": ["name": name]], catalog: SkillCatalog.all) }
    let e1 = SkillCandidate(id: "e1", label: "Emily Chen", handles: [mobile, work], score: 100)
    let e2 = SkillCandidate(id: "e2", label: "Emily Benchley", score: 100)
    let rows: [(String, FakeBook, [SkillGrant: GrantStatus], SkillResult)] = [
        ("Emily", FakeBook(records: records), [:], .needsChoice(ContactsFind.chooseLine(2), options: [e2, e1])),
        ("Emily Chen", FakeBook(records: records), [:], .value(.candidates([e1]), line: ContactsFind.foundLine(1))),
        ("Zachary", FakeBook(records: records), [:], .value(.candidates([]), line: ContactsFind.noneLine)),
        ("Emily", FakeBook(records: records, fails: true), [:], .failed(ContactsFind.readFailedLine)),
        ("Emily", FakeBook(records: records), [.contacts: .denied], .failed(AutomationAccess.missingLine(.contacts, status: .denied)!)),
    ]
    for (name, book, statuses, want) in rows {
        let runner = SkillRunner(registry: SkillRegistry([ContactsFind(reader: book)]), grants: FakeGrants(statuses))
        #expect(await runner.run(find(name), consent: nil) == want, "\(name)")
    }
    // A sound match comes back with its score below an exact one.
    let runner = SkillRunner(registry: SkillRegistry([ContactsFind(reader: FakeBook(records: records))]), grants: FakeGrants())
    guard case .value(.candidates(let c), _) = await runner.run(find("Shivon"), consent: nil) else { Issue.record("Shivon"); return }
    #expect(c.map(\.id) == ["s1"] && (c.first?.score ?? 100) < ContactMatch.spelling)
}
