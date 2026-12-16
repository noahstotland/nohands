import Foundation

/// The pure part of `notes.create` (plan S6): the note's HTML, what the call touches for the bench, the script's result
/// as a HUD line, and the bench reader's listing. The AppleScript runs in `NoHandsMac`.
///
/// Notes takes a note's `body` as HTML, so the title and body are escaped here: a `<`, `&` or quote the user said is
/// text in the note, never markup, and no tag in it can load anything.
public enum NotesSkill {
    /// Notes' name in `AutomationAccess.bundleIDs` and the grant line.
    public static let app = "Notes"
    /// The folder a note goes to when none is set: the default account's own "Notes" folder.
    public static let defaultFolder = "Notes"
    /// The create script's own error number when the folder it was given does not exist.
    public static let noFolderCode = 9101

    /// The note as Notes HTML: the title (when there is one) as a heading, then one `div` per body line. Notes names a
    /// note after its first line.
    public static func html(title: String?, body: String) -> String {
        var out = ""
        if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            out += "<div><h1>\(escape(t.split(whereSeparator: \.isNewline).joined(separator: " ")))</h1></div>"
        }
        for line in body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let l = escape(String(line))
            out += l.isEmpty ? "<div><br></div>" : "<div>\(l)</div>"
        }
        return out
    }

    static func escape(_ s: String) -> String {
        var out = ""
        for c in s.unicodeScalars {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default:
                // Control characters other than tab say nothing in a note.
                if c.properties.generalCategory == .control, c != "\t" { continue }
                out.unicodeScalars.append(c)
            }
        }
        return out
    }

    /// What `notes.create` writes to: the folder, for the bench's gate.
    public static func effect(_ call: SkillCall, folder: String?) -> SkillEffect {
        SkillEffect(skill: call.name, container: folder ?? defaultFolder)
    }

    public static let emptyLine = "nothing to write in the note"
    public static let timeoutLine = "Notes didn't answer: check whether the note was made"
    public static func noFolderLine(_ folder: String) -> String { "no Notes folder called \(folder.prefix(40)): make it first" }
    public static func madeLine(_ folder: String) -> String { "made a note in \(folder.prefix(40))" }
    public static func failedLine(_ code: Int) -> String { "couldn't make the note (error \(code))" }

    /// The create script's result as the skill's result.
    public static func createOutcome(_ result: ChildResult, folder: String) -> SkillResult {
        switch result {
        case .timedOut: return .failed(timeoutLine)
        case .couldNotStart: return .failed(failedLine(-1))
        case .exited(0, _): return .done(madeLine(folder))
        case .exited(let status, let output):
            let code = AutomationAccess.errorCode(in: output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? status
            if code == AutomationAccess.deniedCode {
                return .failed(AutomationAccess.missingLine(.automation(app: app), status: .denied) ?? failedLine(code))
            }
            return .failed(code == noFolderCode ? noFolderLine(folder) : failedLine(code))
        }
    }

    /// Separators the list script puts between notes and between a note's fields (ASCII record and unit separators).
    public static let recordSeparator: Character = "\u{1E}", fieldSeparator: Character = "\u{1F}"

    /// The list script's output as one item per note made at or after `since`, oldest first. Each record is the seconds
    /// from now back to the note's creation (negative), its name and its plain text; `now` is when the script ran.
    public static func listing(_ output: String, folder: String, now: Date, since: Date) -> [SinkItem] {
        output.split(separator: recordSeparator).compactMap { record -> (Date, SinkItem)? in
            let f = record.split(separator: fieldSeparator, maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard f.count == 3, let age = Int(f[0].trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            let made = now.addingTimeInterval(TimeInterval(age))
            // A second of slack: the script's clock reads whole seconds.
            guard made >= since.addingTimeInterval(-1) else { return nil }
            return (made, SinkItem(container: folder, title: f[1], text: f[2], sent: true))
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
