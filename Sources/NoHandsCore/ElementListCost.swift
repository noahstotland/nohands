import Foundation

/// The size of the element text a task appends per turn (plan V5): the classic full list (and the focused text, were
/// it sent in full every turn) against the agent harness's `ElementListing`. Characters, with tokens estimated at four
/// characters a token: a rough rule of thumb, not Claude's tokenizer (the real count needs `count_tokens` and a key),
/// applied the same way to both columns, so the ratio holds better than the token numbers.
public struct ListCost: Equatable, Sendable {
    public var scenario: String
    public var turns: Int
    /// Turn 1 is the same either way; these sum turns 2 and later.
    public var fullLater: Int
    public var diffLater: Int
    public var firstTurn: Int

    public init(scenario: String, turns: Int, fullLater: Int, diffLater: Int, firstTurn: Int) {
        self.scenario = scenario; self.turns = turns; self.fullLater = fullLater; self.diffLater = diffLater; self.firstTurn = firstTurn
    }

    public static func tokens(_ characters: Int) -> Int { (characters + 3) / 4 }

    /// The diff's share of the full list over later turns, in percent.
    public var percent: Int { fullLater == 0 ? 100 : Int((Double(diffLater) / Double(fullLater) * 100).rounded()) }
}

public enum ElementListCost {
    /// One scenario's screens in order, with what the focused text held on each (nil: none).
    public static func measure(_ scenario: String, screens: [ScreenObservation], focus: [FocusRead?] = []) -> ListCost {
        var ledger = ElementLedger()
        var cost = ListCost(scenario: scenario, turns: screens.count, fullLater: 0, diffLater: 0, firstTurn: 0)
        for (i, o) in screens.enumerated() {
            let labels = Self.labels(o)
            let read = i < focus.count ? focus[i] : nil
            // The full column: what a fresh list (and the whole focused text) costs on this turn.
            let full = ElementLedger().listing(o, labels: labels, step: i + 1, focus: read).text.count
            let listing = ledger.listing(o, labels: labels, step: i + 1, focus: read)
            ledger.commit(listing)
            if i == 0 { cost.firstTurn = full } else { cost.fullLater += full; cost.diffLater += listing.text.count }
        }
        return cost
    }

    /// The recorded task-bench replays (`scripts/task-bench-replay.json`): each script's screens in order.
    public static func replays(_ scripts: [ReplayScript]) -> [ListCost] {
        scripts.map { measure("replay " + $0.scenario, screens: $0.screens.map { $0.observation() }) }
    }

    /// Labels for an observation read from a recording, which keeps no frames: identity falls back to role, title and
    /// hint.
    static func labels(_ o: ScreenObservation) -> [Int: UIElementInfo] {
        Dictionary(o.elements.map { ($0.number, UIElementInfo(id: $0.number, frame: .zero, title: $0.title, role: $0.role,
                                                              value: $0.value, states: $0.states, near: $0.near)) },
                   uniquingKeysWith: { a, _ in a })
    }

    // MARK: synthetic sequences

    /// Deterministic sequences shaped like the turns of a task: a Mail window of 110 elements and a long document.
    public static func synthetic() -> [ListCost] {
        let reply = String(repeating: "Thanks for the notes from Friday. ", count: 12)
        var typing: [ScreenObservation] = [], typed: [FocusRead?] = []
        for t in 0..<6 {
            typing.append(mail(rows: 0..<60, to: t == 0 ? "" : "emily@example.com", focus: t == 0 ? "To" : "Message"))
            let body = String(reply.prefix(t * 70))
            typed.append(t == 0 ? nil : .text(body, caret: body.utf16.count))
        }
        let doc = (0..<400).map { "Paragraph \($0) of the quarterly report, with the figures for each region." }.joined(separator: "\n")
        var editing: [ScreenObservation] = [], edits: [FocusRead?] = []
        for t in 0..<6 {
            editing.append(document())
            var text = doc
            let at = text.index(text.startIndex, offsetBy: 15_000)
            text.insert(contentsOf: String(repeating: "x", count: t * 40), at: at)
            edits.append(.text(text, caret: 15_000 * 1 + t * 40))
        }
        return [
            measure("synthetic: read, nothing changes (6 turns)", screens: Array(repeating: mail(rows: 0..<60), count: 6)),
            measure("synthetic: type a reply in Mail (6 turns)", screens: typing, focus: typed),
            measure("synthetic: scroll the message list 5 rows a turn (6 turns)",
                    screens: (0..<6).map { mail(rows: ($0 * 5)..<($0 * 5 + 60)) }),
            measure("synthetic: open a sheet, close it (4 turns)", screens: [mail(rows: 0..<60), sheet(), mail(rows: 0..<60), mail(rows: 0..<60)]),
            measure("synthetic: switch app on turn 3 (5 turns)",
                    screens: [mail(rows: 0..<60), mail(rows: 0..<60), document(), document(), document()]),
            measure("synthetic: edit a 30,000-character document (6 turns)", screens: editing, focus: edits),
        ]
    }

    static func mail(rows: Range<Int>, to: String = "", focus: String = "To") -> ScreenObservation {
        var items: [(String, String, String?)] = []
        for t in ["Apple", "Mail", "File", "Edit", "View", "Mailbox", "Message", "Format", "Window", "Help"] { items.append(("menubaritem", t, nil)) }
        for t in ["Get Mail", "New Message", "Archive", "Delete", "Junk", "Reply", "Reply All", "Forward", "Flag", "Mute", "Move", "Search"] {
            items.append(("button", t, nil))
        }
        for t in ["Inbox", "VIPs", "Flagged", "Drafts", "Sent", "Junk", "Trash", "Archive", "Work", "Family", "Receipts", "Travel"] {
            items.append(("row", t, nil))
        }
        let people = ["Emily Benchley", "Sam Benchley", "Ana Ruiz", "Tom Okafor", "Lee Chen"]
        for k in rows { items.append(("row", "\(people[k % 5]), Re: project update \(k), yesterday", nil)) }
        items += [("textfield", "To", to), ("textfield", "Cc", ""), ("textfield", "Subject", "Re: Friday"), ("textarea", "Message", nil),
                  ("button", "Send", nil), ("button", "Attach", nil)]
        return observation("Mail", "Re: Friday", items, focus: focus)
    }

    static func sheet() -> ScreenObservation {
        var o = observation("Mail", "Re: Friday", [("button", "Choose File", nil), ("button", "Cancel", nil), ("row", "Desktop", nil),
                                                   ("row", "Documents", nil), ("row", "Downloads", nil), ("row", "report.pdf", nil)], focus: nil)
        o.surface = "sheet"
        return o
    }

    static func document() -> ScreenObservation {
        var items: [(String, String, String?)] = []
        for t in ["Apple", "TextEdit", "File", "Edit", "Format", "View", "Window", "Help"] { items.append(("menubaritem", t, nil)) }
        for t in ["Bold", "Italic", "Underline", "Align Left", "Center", "Align Right", "Justify", "Lists", "Spacing"] { items.append(("button", t, nil)) }
        items += [("popupbutton", "Font", "Helvetica"), ("popupbutton", "Size", "12"), ("textarea", "Report", nil)]
        return observation("TextEdit", "Report.rtf", items, focus: "Report")
    }

    static func observation(_ app: String, _ window: String, _ items: [(String, String, String?)], focus: String?) -> ScreenObservation {
        ScreenObservation(app: app, windowTitle: window, mode: .command, elements: items.enumerated().map { i, e in
            ObservedElement(number: i + 1, role: e.0, title: e.1, value: e.2, states: e.1 == focus ? ["focused"] : [])
        })
    }
}
