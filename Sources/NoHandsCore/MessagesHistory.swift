import Foundation

/// One row of the Messages database (`~/Library/Messages/chat.db`) as the read-only query returns it (decision D2:
/// optional, off by default, needs Full Disk Access).
public struct MessagesDatabaseRow: Equatable, Sendable {
    /// `message.text`; often empty on macOS 13 and later, where the text is only in `attributedBody`.
    public var text: String?
    /// `message.attributedBody`: an `NSAttributedString` in the old typedstream format.
    public var attributedBody: Data?
    public var fromMe: Bool
    /// `message.date`: nanoseconds since 2001-01-01 UTC (seconds on old databases).
    public var date: Int64
    /// The sender's address (`handle.id`) for a message not from the user.
    public var handle: String?

    public init(text: String?, attributedBody: Data? = nil, fromMe: Bool, date: Int64, handle: String? = nil) {
        self.text = text; self.attributedBody = attributedBody; self.fromMe = fromMe; self.date = date; self.handle = handle
    }
}

/// The pure part of the `chat.db` path: rows to turns.
public enum MessagesHistory {
    /// `message.date` as a date: over 1e12 it is nanoseconds, else seconds, since 2001-01-01.
    public static func date(_ raw: Int64) -> Date {
        Date(timeIntervalSinceReferenceDate: raw > 1_000_000_000_000 ? Double(raw) / 1e9 : Double(raw))
    }

    /// The text of a row: `text` when it has any, else the string inside `attributedBody`; nil when neither has text.
    public static func text(_ row: MessagesDatabaseRow) -> String? {
        if let t = row.text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        return row.attributedBody.flatMap(attributedBodyText)
    }

    /// The string inside a typedstream `NSAttributedString`: after the `NSString` class name comes a `+` and the
    /// length (one byte; or 0x81 and two bytes, 0x82 and four, little-endian), then that many bytes of UTF-8.
    public static func attributedBodyText(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        let marker = Array("NSString".utf8)
        guard bytes.count > marker.count,
              let at = (0...(bytes.count - marker.count)).first(where: { Array(bytes[$0..<($0 + marker.count)]) == marker }),
              let plus = bytes[(at + marker.count)...].prefix(8).firstIndex(of: 0x2B) else { return nil }
        var i = plus + 1
        guard i < bytes.count else { return nil }
        var length = 0
        switch bytes[i] {
        case 0x81:
            guard i + 2 < bytes.count else { return nil }
            length = Int(bytes[i + 1]) | Int(bytes[i + 2]) << 8; i += 3
        case 0x82:
            guard i + 4 < bytes.count else { return nil }
            length = (0..<4).reduce(0) { $0 | Int(bytes[i + 1 + $1]) << (8 * $1) }; i += 5
        case let b where b < 0x80:
            length = Int(b); i += 1
        default: return nil
        }
        guard length > 0, i + length <= bytes.count, let s = String(bytes: bytes[i..<(i + length)], encoding: .utf8) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// Rows (newest first, as the query sorts them) to turns, oldest first. The user is `SkillTurn.me`, anyone else
    /// their address (the database holds no names); the time is "Tue 15 Dec 09:14" in `timeZone`. A row with no text
    /// (an attachment, a tapback) is left out.
    public static func turns(_ rows: [MessagesDatabaseRow], timeZone: TimeZone = .current) -> [SkillTurn] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "EEE d MMM HH:mm"
        return rows.reversed().compactMap { r in
            guard let t = text(r) else { return nil }
            let speaker = r.fromMe ? SkillTurn.me : (r.handle.flatMap { $0.isEmpty ? nil : $0 } ?? SkillTurn.unknownSpeaker)
            return SkillTurn(speaker: speaker, time: f.string(from: date(r.date)), text: t)
        }
    }

    /// Whether a spoken recipient is an address the database can look up (an email or a phone number).
    public static func isAddress(_ recipient: String) -> Bool { SinkSettings.isAddress(recipient.trimmingCharacters(in: .whitespaces)) }
}
