import Foundation

/// The agent harness's limits on the text a model ends a turn with (plan A4). The classic loop cuts `done`, `stuck` and
/// `ask_user` at 200 characters (`ConversationCall.textLimit`), sized for a small model's one-line statuses; a capable
/// model may report more, and the surfaces that show it decide how much shows where.
public enum AgentText {
    /// A `done` summary: what was done; a long one is read in full on the answer panel, which holds this much.
    public static let doneLimit = AnswerPanelContent.maxCharacters
    /// A `stuck` reason: why, and what the user can do.
    public static let stuckLimit = 600
    /// An `ask_user` question, spoken whole.
    public static let questionLimit = 400
    /// The status row's one line (product rule: the HUD stays one line).
    public static let rowLimit = 100

    /// `text` on the status row: whole when it fits (`whole` true); else its first sentence when that fits; else cut at
    /// a word with "…".
    public static func row(_ text: String, limit: Int = rowLimit) -> (line: String, whole: Bool) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > limit else { return (t, true) }
        let head = String(t.prefix(limit))
        // The first sentence end in the head ("." "!" "?" then a space), not one in the first few characters ("Mr. ").
        var end: String.Index?
        var i = head.startIndex
        while i < head.endIndex {
            let next = head.index(after: i)
            if ".!?".contains(head[i]), next < head.endIndex, head[next] == " ", head.distance(from: head.startIndex, to: i) >= 12 {
                end = next
                break
            }
            i = next
        }
        if let end { return (String(head[..<end]), false) }
        let cut = head.prefix(limit - 1)
        let word = cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? String(cut)
        return (word + "…", false)
    }
}
