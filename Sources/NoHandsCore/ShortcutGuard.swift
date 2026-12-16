import Foundation

/// Code-level safety net for the task loop: a model step may not close a tab/window (command-w) or quit an app
/// (command-q), or run the same through its menu item ("Close Window", "Quit Safari"), unless the user's goal asks for that specific thing. Words are matched exactly (no prefixes), so
/// "quite" or "closet" allow nothing, and "close this tab" allows command-w but not command-q.
public enum ShortcutGuard {
    /// Goal words that allow each guarded key. "shut" allows both ("shut the tab", "shut down Slack").
    static let allowWords: [Key: Set<String>] = [
        .w: ["close", "closes", "closing", "closed", "shut"],
        .q: ["quit", "quits", "quitting", "exit", "exiting", "shut"],
    ]

    /// Words in a menu item's title that make it the menu form of each guarded chord.
    private static let titleWordsFor: [Key: Set<String>] = [
        .w: ["close", "closes", "closing", "shut"],
        .q: ["quit", "quits", "quitting", "shut"],
    ]

    /// `close_app` quits: it needs a quit word or a close word.
    private static let closeAppWords: Set<String> = allowWords[.w]!.union(allowWords[.q]!)

    /// The line for an `app.quit` the request did not ask for in words.
    static func quitWordsLine(_ app: String?) -> String {
        let name = SkillActions.clean(app)
        return name.isEmpty ? "not quitting: say quit and the app's name" : "not quitting \(name): say quit \(name)"
    }

    /// Whether the goal has a close word (the list command-w uses); `TabGuard` closes tabs on the same words.
    static func allowsClose(goal: String) -> Bool {
        !allowWords[.w]!.isDisjoint(with: IrreversibleGuard.goalVerbs(goal))
    }

    /// A failure message when `actions` contain a guarded chord (or a `close_app`) the goal does not ask for;
    /// nil when allowed.
    public static func blocked(_ actions: [Action], goal: String) -> String? {
        // A word after a negation in its clause ("don't quit Safari") asks for nothing.
        let words = IrreversibleGuard.goalVerbs(goal)
        for action in actions {
            switch action {
            case .pressKey(let chord):
                guard chord.modifiers.contains(.command), let allowed = allowWords[chord.key] else { continue }
                if allowed.isDisjoint(with: words) {
                    return "blocked: command-\(chord.key.rawValue) not allowed for this request"
                }
            case .closeApp:
                if closeAppWords.isDisjoint(with: words) { return "blocked: close_app not allowed for this request" }
            case .menuItem(let title, _):
                if let why = menuTitleBlocked(title, words: words) { return why }
            case .clickIn(.menubar, let name):
                // The same menu items as `menu_item`, reached by a different step: an Apple menu item or a lookalike
                // is refused whatever the goal says, and a quit or close title needs its goal word.
                if MenuMatch.isAppleMenuTitle(MenuMatch.leaf(of: name) ?? name) || MenuMatch.isLookalike(name) {
                    return "blocked: \(name) is an Apple menu item"
                }
                if let why = menuTitleBlocked(name, words: words) { return why }
            case .skill(let call):
                // An adapted skill is judged as the action it runs (`app.quit` as `close_app`). The router picks
                // `app.quit` for words like "get out of Keynote", which may as well mean leave the slideshow: the quit
                // word stays required, and the line says what to say.
                if case .success(let adapted)? = SkillActions.adapt(call), let why = blocked([adapted], goal: goal) {
                    return call.name == "app.quit" ? quitWordsLine(call.text("app")) : why
                }
            default:
                continue
            }
        }
        return nil
    }

    // MARK: Chords that send, submit, delete or empty the Trash

    static let mail = "com.apple.mail", finder = "com.apple.finder", messages = "com.apple.MobileSMS"

    /// The chords a model step may not press unless the goal says the verb (or the user says yes), as the button they
    /// stand for: every verb here is one the confirmation guard asks about. Packs can add rows (`PackSet.guardedChords`),
    /// never remove one.
    public static let guardedChords: [GuardedChord] = {
        let sends = ["send", "submit", "post"]
        return [
            GuardedChord(KeyChord(.d, [.command, .shift]), verbs: ["send"], apps: [mail]),
            GuardedChord(KeyChord(.return, [.command]), verbs: sends),
            GuardedChord(KeyChord(.return, [.control]), verbs: sends),
            GuardedChord(KeyChord(.delete, [.command]), verbs: ["delete"], apps: [finder, mail, messages, "com.apple.Photos"],
                         menuTitle: "Move to Trash"),
            GuardedChord(KeyChord(.delete, [.command, .option]), verbs: ["delete"], apps: [finder]),
            GuardedChord(KeyChord(.delete, [.command, .shift]), verbs: ["empty trash"], apps: [finder]),
            GuardedChord(KeyChord(.delete, [.command, .option, .shift]), verbs: ["empty trash"], apps: [finder]),
        ]
    }()

    /// Apps whose message field sends on a plain Return (Mail's body takes a new line instead).
    public static let returnSendsApps: Set<String> = [
        messages, "com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.microsoft.teams2", "com.microsoft.teams",
        "net.whatsapp.WhatsApp", "desktop.WhatsApp", "ru.keepcoder.Telegram", "org.telegram.desktop",
        "org.whispersystems.signal-desktop",
    ]

    /// The bundle ID of the app an `open_app` step, a Dock click or a window action brings forward, when the guard knows its name; nil
    /// for any other action or app. Unknown after a switch, every chord row applies and a Return may be Send.
    static func bundleID(opening action: Action) -> String? {
        let name: String
        switch action {
        case .openApp(let app): name = app
        case .clickIn(.dock, let app): name = app
        case .windowAction(_, let app?, _): name = app
        default: return nil
        }
        var key = name.trimmingCharacters(in: .whitespaces).lowercased()
        if key.hasSuffix(".app") { key.removeLast(4) }
        let known: [String: String] = [
            "finder": finder, "mail": mail, "messages": messages, "photos": "com.apple.Photos", "slack": "com.tinyspeck.slackmacgap",
            "discord": "com.hnc.Discord", "microsoft teams": "com.microsoft.teams2", "teams": "com.microsoft.teams2",
            "whatsapp": "net.whatsapp.WhatsApp", "telegram": "ru.keepcoder.Telegram", "signal": "org.whispersystems.signal-desktop",
            // Apps where a Return in a field does not send, so a step that opens one is not asked about every Return.
            "safari": "com.apple.Safari", "google chrome": "com.google.Chrome", "chrome": "com.google.Chrome",
            "firefox": "org.mozilla.firefox", "arc": "company.thebrowser.Browser", "notes": "com.apple.Notes",
            "textedit": "com.apple.TextEdit", "terminal": "com.apple.Terminal", "music": "com.apple.Music",
            "spotify": "com.spotify.client", "calendar": "com.apple.iCal", "system settings": "com.apple.systempreferences",
        ]
        return known[key]
    }

    /// The verb to ask about before `action` runs: it is a guarded chord, or the menu form of one, that applies in `app`
    /// and that none of its verbs in `goalWords` allow. Nil when nothing matches or every match is allowed.
    static func heldVerb(_ action: Action, goalWords: Set<String>, app: String?, packs: PackSet) -> String? {
        let rows = (guardedChords + packs.guardedChords).filter { $0.applies(in: app) }
        let hits: [GuardedChord]
        switch action {
        case .pressKey(let chord): hits = rows.filter { $0.matches(chord) }
        case .menuItem(let path, _): hits = rows.filter { $0.menuNamed(MenuMatch.leaf(of: path)) }
        case .clickIn(.menubar, let name): hits = rows.filter { $0.menuNamed(MenuMatch.leaf(of: name) ?? name) }
        default: return nil
        }
        let held = hits.first { row in !row.verbs.contains { IrreversibleGuard.allows(verbNamed: $0, goalWords: goalWords) } }
        return held?.verbs.first
    }

    /// "Close Window", "Quit Chrome": the menu form of the guarded chords asks the same of the goal. Split like
    /// IrreversibleGuard does (every non letter or digit is a break), so "File>Close Window" and "Close…" are seen.
    /// "Exit Full Screen" and "Reopen Closed Tab" are not close or quit commands.
    private static func menuTitleBlocked(_ title: String, words: Set<String>) -> String? {
        let titleWords = Set(title.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " }
            .reduce(into: "") { $0.append($1) }.split(separator: " ").map(String.init))
        for (key, allowed) in allowWords where !titleWordsFor[key]!.isDisjoint(with: titleWords) && allowed.isDisjoint(with: words) {
            return "blocked: menu item \(title) not allowed for this request"
        }
        return nil
    }
}

/// A key chord that sends, submits, deletes or empties the Trash, and the goal words that let a model step press it.
public struct GuardedChord: Sendable, Equatable {
    public let chord: KeyChord
    /// `IrreversibleGuard` verb names: a goal word for any one allows the chord; the first is the one asked about.
    public let verbs: [String]
    /// Bundle IDs it applies in; nil means every app.
    public let apps: Set<String>?
    /// The menu item that does the same when its title names no guarded verb ("Move to Trash").
    public let menuTitle: String?

    public init(_ chord: KeyChord, verbs: [String], apps: Set<String>? = nil, menuTitle: String? = nil) {
        self.chord = KeyChord(Self.plainKey(chord.key), chord.modifiers.subtracting([.function]))
        self.verbs = verbs
        self.apps = apps
        self.menuTitle = menuTitle
    }

    /// Forward delete is fn-Delete: it presses the same row.
    private static func plainKey(_ key: Key) -> Key { key == .forwardDelete ? .delete : key }

    /// Same key and exactly the same modifiers, ignoring function.
    public func matches(_ pressed: KeyChord) -> Bool {
        Self.plainKey(pressed.key) == chord.key && pressed.modifiers.subtracting([.function]) == chord.modifiers
    }

    /// An unknown front app (nil) gets every row.
    public func applies(in app: String?) -> Bool {
        guard let apps, let app else { return true }
        return apps.contains(app)
    }

    /// Whether a menu title can press the menu form: its words hold `menuTitle`'s words in a row, or, since menu items
    /// are found by words at run time, each of its words starts a word of `menuTitle` ("Trash", "Move" for "Move to Trash").
    func menuNamed(_ title: String?) -> Bool {
        guard let menuTitle, let title else { return false }
        let have = MenuMatch.fold(title), want = MenuMatch.fold(menuTitle)
        guard !have.isEmpty, !want.isEmpty else { return false }
        if have.allSatisfy({ word in want.contains { $0.hasPrefix(word) } }) { return true }
        guard have.count >= want.count else { return false }
        return (0...(have.count - want.count)).contains { Array(have[$0..<($0 + want.count)]) == want }
    }
}
