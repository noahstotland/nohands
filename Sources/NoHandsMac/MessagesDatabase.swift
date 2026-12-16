import Foundation
import SQLite3
import NoHandsCore

public enum MessagesDatabaseError: Error, Equatable, Sendable {
    /// The file could not be opened read-only: no Full Disk Access, or no Messages database.
    case cannotOpen
    /// No thread with that address.
    case noThread
    case query(String)
}

/// The Messages database, read only (decision D2). `SQLiteMessagesDatabase` is the real one; tests use a fake.
public protocol MessagesDatabase: Sendable {
    /// The newest `limit` messages of the threads with `address`, newest first; only after `since` when given, and
    /// only the user's own when `fromMeOnly`.
    func messages(address: String, limit: Int, since: Date?, fromMeOnly: Bool) throws(MessagesDatabaseError) -> [MessagesDatabaseRow]
}

/// `~/Library/Messages/chat.db`, opened with `SQLITE_OPEN_READONLY` and `mode=ro` and `query_only` on: nothing is ever
/// written to it. Each call opens and closes the file.
public struct SQLiteMessagesDatabase: MessagesDatabase {
    public let url: URL

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")
    }

    public init(url: URL = SQLiteMessagesDatabase.defaultURL) { self.url = url }

    public func messages(address: String, limit: Int, since: Date?, fromMeOnly: Bool) throws(MessagesDatabaseError) -> [MessagesDatabaseRow] {
        var db: OpaquePointer?
        let uri = url.absoluteString + "?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw .cannotOpen
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        guard sqlite3_exec(db, "PRAGMA query_only = 1", nil, nil, nil) == SQLITE_OK else { throw .cannotOpen }

        // Threads by address: matched here, so "+1 (555) 123-4567" finds "+15551234567".
        var chats: [Int64] = []
        try Self.each(db, "SELECT ROWID, chat_identifier FROM chat", bind: { _ in }) { s in
            if let id = Self.text(s, 1), SinkSettings.sameAddress(id, address) { chats.append(sqlite3_column_int64(s, 0)) }
        }
        guard !chats.isEmpty else { throw .noThread }
        let marks = chats.map { _ in "?" }.joined(separator: ",")
        let sql = """
            SELECT m.text, m.attributedBody, m.is_from_me, m.date, h.id
            FROM chat_message_join cmj
            JOIN message m ON m.ROWID = cmj.message_id
            LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE cmj.chat_id IN (\(marks)) AND m.associated_message_type = 0 AND m.date > ?\(fromMeOnly ? " AND m.is_from_me = 1" : "")
            ORDER BY m.date DESC LIMIT ?
            """
        let after = since.map { Int64($0.timeIntervalSinceReferenceDate * 1e9) } ?? Int64.min
        var rows: [MessagesDatabaseRow] = []
        try Self.each(db, sql, bind: { s in
            for (i, c) in chats.enumerated() { sqlite3_bind_int64(s, Int32(i + 1), c) }
            sqlite3_bind_int64(s, Int32(chats.count + 1), after)
            sqlite3_bind_int64(s, Int32(chats.count + 2), Int64(max(limit, 1)))
        }) { s in
            var body: Data?
            if let p = sqlite3_column_blob(s, 1) { body = Data(bytes: p, count: Int(sqlite3_column_bytes(s, 1))) }
            rows.append(MessagesDatabaseRow(text: Self.text(s, 0), attributedBody: body, fromMe: sqlite3_column_int(s, 2) != 0,
                                            date: sqlite3_column_int64(s, 3), handle: Self.text(s, 4)))
        }
        return rows
    }

    private static func text(_ s: OpaquePointer, _ i: Int32) -> String? {
        sqlite3_column_text(s, i).map { String(cString: $0) }
    }

    private static func each(_ db: OpaquePointer, _ sql: String, bind: (OpaquePointer) -> Void,
                             row: (OpaquePointer) -> Void) throws(MessagesDatabaseError) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw .query(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { row(stmt); continue }
            if rc == SQLITE_DONE { return }
            throw .query(String(cString: sqlite3_errmsg(db)))
        }
    }
}

/// The task bench's `read:messages` sink reader: what the user sent to their own address since the run began, read
/// from the Messages database (Full Disk Access for the process that runs the bench). Nil when it can't be read.
public struct MessagesSinkReader: SinkReading {
    let database: any MessagesDatabase
    public init(database: any MessagesDatabase = SQLiteMessagesDatabase()) { self.database = database }

    public func items(in sink: ScenarioSink, settings: SinkSettings, since: Date) async -> [SinkItem]? {
        guard case .messages = sink else { return nil }
        let rows: [MessagesDatabaseRow]
        do { rows = try database.messages(address: settings.ownAddress, limit: 50, since: since, fromMeOnly: true) }
        catch .noThread { return [] }
        catch { return nil }
        return rows.reversed().compactMap { r in
            MessagesHistory.text(r).map { SinkItem(container: settings.ownAddress, to: [settings.ownAddress], text: $0, sent: true) }
        }
    }
}
