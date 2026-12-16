import Foundation

/// The selected text of the focused element as the Mac layer found it, for "read that" (NH-399).
public enum SelectionRead: Equatable, Sendable {
    case text(String)
    /// A password field has focus: nothing was read.
    case secure
    /// Nothing is selected, or the app does not report a selection.
    case none
}

/// What "read that" says aloud and what its row shows. The text is the user's: it goes only to the Mac's own voice.
public enum ReadAloud: Equatable, Sendable {
    /// Say `text`; `row` is the row's line.
    case say(String, row: String)
    /// Say nothing; the row fails with this line.
    case refuse(String)

    /// The most characters read in one go; a longer selection is read up to the last word that fits.
    public static let limit = 4_000
    public static let nothingSelected = "select some text first"
    public static let passwordField = "can't read a password field"
    public static let reading = "reading aloud"
    public static let readingStart = "reading the first 4,000 characters"

    public static func plan(_ read: SelectionRead) -> ReadAloud {
        switch read {
        case .secure: return .refuse(passwordField)
        case .none: return .refuse(nothingSelected)
        case .text(let raw):
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return .refuse(nothingSelected) }
            guard text.count > limit else { return .say(text, row: reading) }
            let head = text.prefix(limit)
            let cut = head.lastIndex(where: \.isWhitespace).map { head[..<$0] } ?? head
            return .say(String(cut).trimmingCharacters(in: .whitespacesAndNewlines), row: readingStart)
        }
    }
}
