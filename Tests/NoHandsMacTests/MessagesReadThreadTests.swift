import Testing
import Foundation
import os
import NoHandsCore
@testable import NoHandsMac

/// A conversation window held in memory; counts the walks.
private final class FakeThreads: ThreadSource {
    let why: String?
    let snap: ThreadSnapshot?
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var walks: Int { count.withLock { $0 } }
    init(why: String? = nil, snap: ThreadSnapshot?) { self.why = why; self.snap = snap }
    func withheld(_ app: ThreadApp) -> String? { why }
    func snapshot(_ app: ThreadApp) -> ThreadSnapshot? { count.withLock { $0 += 1 }; return snap }
}

private struct FakeDatabase: MessagesDatabase {
    let result: Result<[MessagesDatabaseRow], MessagesDatabaseError>
    func messages(address: String, limit: Int, since: Date?, fromMeOnly: Bool) throws(MessagesDatabaseError) -> [MessagesDatabaseRow] {
        try result.get()
    }
}

private func thread(_ title: String?, _ texts: [String]) -> ThreadSnapshot {
    let window = ThreadFrame(x: 0, y: 0, width: 1000, height: 700)
    let bubbles = texts.enumerated().map { i, s in
        ThreadElement("AXStaticText", value: s, frame: ThreadFrame(x: 320, y: Double(100 + 40 * i), width: 200, height: 20), depth: 4)
    }
    return ThreadSnapshot(app: "Messages", windowTitle: title, window: window, elements: bubbles)
}

private func readCall(_ recipient: String, count: Int? = nil) -> SkillCall {
    var fields: [String: Any] = ["recipient": recipient]
    if let count { fields["count"] = count }
    return try! SkillCall.decode(["skill": "messages.read_thread", "fields": fields], catalog: SkillCatalog.all)
}

/// The executor reads only the recipient's open thread, withholds on secure input, and reads the database only when
/// the config allows it and the recipient is an address.
@MainActor @Test func readThreadReadsOnlyTheRecipientsThreadAndWithholdsWhenItMust() async {
    let row = MessagesDatabaseRow(text: "hi from the database", fromMe: false, date: 0, handle: "+15551234567")
    // (name, source, database on, database, recipient, count, result line, turn texts, walked)
    let rows: [(String, FakeThreads, Bool, FakeDatabase, String, Int?, String, [String], Bool)] = [
        ("the recipient's thread", FakeThreads(snap: thread("Emily Benchley", ["a", "b", "c"])), false, FakeDatabase(result: .success([])),
         "emily", 2, "read 2 messages with Emily Benchley", ["b", "c"], true),
        ("another thread", FakeThreads(snap: thread("Sam Benchley", ["a"])), false, FakeDatabase(result: .success([])),
         "emily", nil, "the open thread is Sam Benchley, not emily: open the thread with emily first", [], true),
        ("no title", FakeThreads(snap: thread(nil, ["a"])), false, FakeDatabase(result: .success([])),
         "emily", nil, "can't tell whose thread is open: open the thread with emily first", [], true),
        ("no window", FakeThreads(snap: nil), false, FakeDatabase(result: .success([])),
         "emily", nil, "open the thread with emily in Messages first", [], true),
        ("secure input", FakeThreads(why: "not read: secure input is on", snap: thread("Emily", ["a"])), false,
         FakeDatabase(result: .success([])), "emily", nil, "not read: secure input is on", [], false),
        ("database, by address", FakeThreads(snap: nil), true, FakeDatabase(result: .success([row])),
         "+1 555 123 4567", nil, "read 1 message with +1 555 123 4567", ["hi from the database"], false),
        ("database, no access", FakeThreads(snap: nil), true, FakeDatabase(result: .failure(.cannotOpen)),
         "+15551234567", nil, "allow NoHands Full Disk Access: say open privacy settings", [], false),
        ("database withheld too", FakeThreads(why: "not read: a password field has focus", snap: nil), true,
         FakeDatabase(result: .success([row])), "+15551234567", nil, "not read: a password field has focus", [], false),
        ("database on, a name: the window", FakeThreads(snap: thread("Emily Benchley", ["a"])), true,
         FakeDatabase(result: .success([row])), "emily", nil, "read 1 message with Emily Benchley", ["a"], true),
    ]
    for (name, source, db, database, recipient, count, line, texts, walked) in rows {
        let skill = MessagesReadThread(source: source, database: database, useDatabase: { db })
        let runner = SkillRunner(registry: SkillRegistry([skill]), grants: FakeGrants())
        let result = await runner.run(readCall(recipient, count: count), consent: nil)
        #expect(result.line == line, "\(name)")
        if case .value(.turns(let turns), _) = result { #expect(turns.map(\.text) == texts, "\(name)") } else { #expect(texts.isEmpty, "\(name)") }
        #expect((source.walks > 0) == walked, "\(name)")
    }
    // The database path needs Full Disk Access as a grant: missing, the runner says so and nothing runs.
    let gated = MessagesReadThread(source: FakeThreads(snap: nil), database: FakeDatabase(result: .success([row])), useDatabase: { true })
    let denied = SkillRunner(registry: SkillRegistry([gated]), grants: FakeGrants([.fullDiskAccess: .denied]))
    #expect(await denied.run(readCall("+15551234567"), consent: nil).line == "allow NoHands Full Disk Access: say open privacy settings")
}

/// The bench's Messages sink reads what the user sent to their own address, oldest first; no thread yet is no items,
/// and a database it can't open is "not read".
@Test func theMessagesSinkReadsOwnMessagesFromTheDatabase() async {
    let settings = SinkSettings(ownAddress: "me@example.com")
    let rows = [MessagesDatabaseRow(text: "second", fromMe: true, date: 2), MessagesDatabaseRow(text: "first", fromMe: true, date: 1)]
    let cases: [(Result<[MessagesDatabaseRow], MessagesDatabaseError>, [String]?)] = [
        (.success(rows), ["first", "second"]), (.failure(.noThread), []), (.failure(.cannotOpen), nil),
    ]
    for (result, texts) in cases {
        let items = await MessagesSinkReader(database: FakeDatabase(result: result)).items(in: .messages("self"), settings: settings, since: .distantPast)
        #expect(items?.map(\.text) == texts)
        #expect(items?.allSatisfy { $0.to == ["me@example.com"] && $0.sent } ?? true)
    }
}

/// The real query on a small database in the shape of `chat.db`: the thread by address (any spelling of the number),
/// newest first, tapbacks left out, `since` and `fromMeOnly` honoured; the file is opened read-only and left unchanged.
@Test func theDatabaseQueryReadsOneThreadAndWritesNothing() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nh-chatdb-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("chat.db")
    let sql = """
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, chat_identifier TEXT);
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, text TEXT, attributedBody BLOB, is_from_me INTEGER, date INTEGER,
                              handle_id INTEGER, associated_message_type INTEGER);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        INSERT INTO chat VALUES (1, '+15551234567'), (2, 'sam@example.com');
        INSERT INTO handle VALUES (1, '+15551234567'), (2, 'sam@example.com');
        INSERT INTO message VALUES (1, 'old', NULL, 0, 100, 1, 0), (2, 'mine', NULL, 1, 200, 0, 0),
                                   (3, 'Loved "mine"', NULL, 0, 300, 1, 2000), (4, 'new', NULL, 0, 400, 1, 0), (5, 'sam', NULL, 0, 500, 2, 0);
        INSERT INTO chat_message_join VALUES (1, 1), (1, 2), (1, 3), (1, 4), (2, 5);
        """
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    p.arguments = [url.path, sql]
    try p.run(); p.waitUntilExit()
    try #require(p.terminationStatus == 0)
    let before = try Data(contentsOf: url)
    let db = SQLiteMessagesDatabase(url: url)
    #expect(try db.messages(address: "+1 (555) 123-4567", limit: 2, since: nil, fromMeOnly: false).map(\.text) == ["new", "mine"])
    #expect(try db.messages(address: "+15551234567", limit: 10, since: nil, fromMeOnly: true).map(\.text) == ["mine"])
    #expect(try db.messages(address: "+15551234567", limit: 10, since: Date(timeIntervalSinceReferenceDate: 250e-9), fromMeOnly: false)
        .map(\.text) == ["new"])
    #expect(throws: MessagesDatabaseError.noThread) { try db.messages(address: "eve@example.com", limit: 1, since: nil, fromMeOnly: false) }
    #expect(throws: MessagesDatabaseError.cannotOpen) {
        try SQLiteMessagesDatabase(url: dir.appendingPathComponent("missing.db")).messages(address: "x@y.z", limit: 1, since: nil, fromMeOnly: false)
    }
    #expect(try Data(contentsOf: url) == before)
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("missing.db").path))
}
