import Foundation

/// A fast reading that named something that is not there (NH-240): `open <words>` with no app of that name, `go to
/// <words>` where there is no address bar, `click <name>` with no such element, a tab by name with no such tab. The
/// grammar reads the verb, not the screen, so "open the website channel" in Slack is an app called "the website
/// channel". Nothing has run when one of these is found: the pipeline looks for the thing on the screen (`onScreen`)
/// and otherwise hands the phrase to the model with `note`, instead of showing the failure.
public struct Misread: Equatable, Sendable {
    public enum Reading: String, Equatable, Sendable, Decodable { case app, address, element, tab }

    public let reading: Reading
    /// The words that named the thing, as the grammar kept them ("the website channel").
    public let name: String
    /// The click that was asked for (`right click …`); a plain click for the other readings.
    public let button: MouseButton
    public let count: Int
    /// The elements on the screen whose titles share a word with the name (`noting`). The task lists them first: the
    /// model's element list is cut short (40 on the local model), and a small model picks from what it is shown. nil
    /// when the list a request shows does not start with them (`unlisted`), so the note says nothing about the list.
    public private(set) var related: [UIElementInfo]?

    init(_ reading: Reading, _ name: String, button: MouseButton = .left, count: Int = 1) {
        self.reading = reading; self.name = name; self.button = button; self.count = count
    }

    /// `go to <words>` where the words are no web address: command-L, the words, Return. Outside a browser there is no
    /// address bar, so those keys would type the words into whatever has the focus and press Return (in a chat app,
    /// send them). Checked before anything runs. `phrase` is the spoken words (`CommandGrammar.normalize`): the typed
    /// text must be the words said after "go to", so a pack's own phrase with those keys and its fixed text still runs.
    public static func beforeRunning(_ actions: [Action], phrase: [String], browserInFront: () -> Bool) -> Misread? {
        guard actions.count == 3, case .pressKey(KeyChord(.l, [.command])) = actions[0],
              case .typeText(let words) = actions[1], case .pressKey(KeyChord(.return)) = actions[2] else { return nil }
        // Letters only: the grammar may have joined or split a compound ("web site") on the way.
        let typed = CommandGrammar.normalize(words).joined()
        guard !typed.isEmpty, phrase.joined().contains("goto" + typed), !browserInFront() else { return nil }
        return Misread(.address, words)
    }

    /// A command that names one thing and failed because the executor found nothing by that name. Each of these
    /// failures comes back before anything is pressed. A name that fits two elements is not one: the row asks for the
    /// label number as before.
    public static func afterFailure(_ actions: [Action], failure: String) -> Misread? {
        guard actions.count == 1 else { return nil }
        switch actions[0] {
        case .openApp(let name) where failure.hasPrefix("no app named"):
            return Misread(.app, name)
        case .click(.element(let name), let button, let count) where failure.hasPrefix("no element named"):
            return Misread(.element, name, button: button, count: count)
        case .goToTab(.named(let name)) where failure.hasPrefix("no tab called") || failure == noBrowser:
            return Misread(.tab, name)
        default:
            return nil
        }
    }

    /// The executor's failure for a tab command with no browser in front.
    public static let noBrowser = "no browser in front"

    /// Words that say whose or which, not what it is called.
    static let determiners: Set<String> = ["the", "a", "an", "my", "this", "that"]
    /// A closing noun that says what kind of thing the name belongs to ("the website channel", "the pins tab"). Titles
    /// on screen rarely carry it.
    static let kindWords: Set<String> = LabelAssigner.roleWords.union([
        "channel", "tab", "folder", "page", "menu", "section", "conversation", "chat", "thread", "item", "list", "view",
        "panel", "pane", "window", "project", "file", "document", "note", "playlist", "mailbox", "board", "workspace",
        "group", "row", "option",
    ])

    /// The spoken name as the titles it may stand for, most literal first: as said, without its determiners, and
    /// without a closing kind word. In `KnownTargets.key` form.
    var titles: [String] {
        var words = LabelAssigner.comparable(name)
        var out = [words]
        while let first = words.first, words.count > 1, Self.determiners.contains(first) { words.removeFirst() }
        out.append(words)
        if words.count > 1, let last = words.last, Self.kindWords.contains(last) { out.append(words.dropLast()) }
        var seen: Set<String> = []
        return out.map { $0.joined(separator: " ") }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The visible element the name stands for, found on the Mac with no model. The first of `titles` that is the
    /// whole title of an element wins (the first such element in walk order, as `click <name>` picks among equal
    /// titles). Failing that, the shortest of `titles` when exactly one title starts with it as whole words ("website"
    /// for a row titled "website, 2 unread"). nil for anything looser, which the model decides with the screen, and
    /// for a title a near miss may never reach (send, delete, close, quit: the model's steps are guarded, this click
    /// is not), and for a name that starts with "a" or "an".
    public func onScreen(_ elements: [UIElementInfo]) -> UIElementInfo? {
        let keyed = elements.map { ($0, KnownTargets.key($0.title)) }
        func allowed(_ hit: (UIElementInfo, String)?) -> UIElementInfo? {
            hit.flatMap { LabelAssigner.nearRefused($0.1) ? nil : $0.0 }
        }
        for title in titles {
            if let hit = keyed.first(where: { $0.1 == title }) { return allowed(hit) }
        }
        // "a new chrome window" asks for a thing to be made (NH-262): only a whole title may stand for it.
        guard let core = titles.last, core.count >= LabelAssigner.minimumLooseLength,
              !["a", "an"].contains(LabelAssigner.comparable(name).first ?? "") else { return nil }
        let starts = keyed.filter { $0.1.hasPrefix(core + " ") }
        return Set(starts.map(\.1)).count == 1 ? allowed(starts.first) : nil
    }

    /// The click on what `onScreen` found: by its own title, which the executor resolves to that element first.
    public func click(_ element: UIElementInfo) -> [Action] {
        [.click(.element(named: element.title), button: button, count: count)]
    }

    /// How many related elements go first in the list.
    static let relatedLimit = 8

    /// This misread with `related` read from the whole screen: the first element of each distinct title that holds
    /// every word of the name (not a determiner, a kind word or a word under three letters), or, when no title holds
    /// them all, of each title that holds one.
    public func noting(_ elements: [UIElementInfo]) -> Misread {
        let words = Set((titles.last ?? "").split(separator: " ").map(String.init)
            .filter { $0.count >= LabelAssigner.minimumLooseLength && !Self.kindWords.contains($0) && !Self.determiners.contains($0) })
        var seen: Set<String> = [], all: [UIElementInfo] = [], some: [UIElementInfo] = []
        for e in elements {
            let key = KnownTargets.key(e.title)
            let shared = words.intersection(key.split(separator: " ").map(String.init)).count
            guard shared > 0, seen.insert(key).inserted else { continue }
            if shared == words.count { all.append(e) } else { some.append(e) }
        }
        var noted = self
        noted.related = Array((all.isEmpty ? some : all).prefix(Self.relatedLimit))
        return noted
    }

    /// This misread for a request whose list does not start with `related`: any screen after the task's first, or
    /// one whose number badges are showing.
    public func unlisted() -> Misread {
        var plain = self
        plain.related = nil
        return plain
    }

    /// What the model request says under the goal (`ClaudeRequestBuilder.userBlocks`): code's own words around the
    /// spoken name, so the model neither gives the failed reading back nor clicks something else.
    public var note: String {
        let said = "\"" + ClaudeRequestBuilder.sanitize(name, limit: 80) + "\""
        let tried: String
        switch reading {
        case .app:
            tried = "these words were first taken for an app called \(said); there is no app called that, so open_app fails."
        case .address:
            tried = "these words were first taken for a place to type into a browser's address bar, but the app in "
                + "front is not a browser and \(said) is not a web address. Nothing was typed."
        case .element:
            tried = "no element on the screen is titled \(said): the words describe the thing rather than quote its title."
        case .tab:
            tried = "no browser tab is called \(said), or no browser is in front. It may be a tab, view or section "
                + "inside the app in front."
        }
        let listed: String
        switch related?.count {
        case nil: listed = ""
        case 0: listed = " No element on the screen has a word of that name in its title."
        case 1: listed = " Element 1 in the list is the only one with a word of that name in its title."
        case let n?: listed = " Elements 1 to \(n) in the list are the ones with a word of that name in their titles."
        }
        return "Note: \(tried) The user means something in the app in front (a channel, conversation, tab, folder, "
            + "section, link or button).\(listed) If exactly one element fits the name, click it. If several fit "
            + "equally, ask which. If none fits, use find with the name's own words, or answer stuck. Never click an "
            + "element whose title is a different name."
    }

    /// The row when there is no model to ask and nothing ran: `go to <words>` outside a browser. The other readings
    /// keep the executor's failure.
    public var noModelHint: String { "nothing called \(name) here: say show numbers" }
}
