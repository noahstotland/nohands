import Foundation
import CoreGraphics

/// What the executor checks just before it presses something in a model step: the goal, and the verbs the user
/// already said yes to for this step.
public struct PressGuard: Sendable, Equatable {
    public var goal: String
    public var confirmed: Set<String>

    public init(goal: String, confirmed: Set<String> = []) {
        self.goal = goal
        self.confirmed = confirmed
    }
}

/// Finds a step that is about to press an irreversible button (Send, Delete, Place order, ...) the user's goal did
/// not name. The task runner pauses such a step for a spoken yes (`ConfirmAnswer`) instead of running it on a guess.
/// Words are matched whole ("Sender", "Sent" and "Posts" are not buttons to ask about), and each verb is allowed
/// only by its own forms in the goal: "buy a lamp" allows Buy but not Place order.
public enum IrreversibleGuard {
    private struct Verb {
        /// What the user hears in "say yes to ...", and the imperative words the element's name must contain in a row.
        let name: String
        /// Goal words that allow the verb: every set needs one of its words in the goal.
        let allowedBy: [Set<String>]

        init(_ name: String, allowedBy: [Set<String>]) {
            self.name = name
            self.allowedBy = allowedBy
        }
    }

    private static let verbs: [Verb] = [
        Verb("send", allowedBy: [["send", "sends", "sending", "sent"]]),
        Verb("delete", allowedBy: [["delete", "deletes", "deleting", "deleted"]]),
        Verb("remove", allowedBy: [["remove", "removes", "removing", "removed"]]),
        Verb("discard", allowedBy: [["discard", "discards", "discarding", "discarded"]]),
        Verb("pay", allowedBy: [["pay", "pays", "paying", "paid"]]),
        Verb("buy", allowedBy: [["buy", "buys", "buying", "bought"]]),
        Verb("purchase", allowedBy: [["purchase", "purchases", "purchasing", "purchased"]]),
        Verb("checkout", allowedBy: [["checkout"]]),
        Verb("confirm", allowedBy: [["confirm", "confirms", "confirming", "confirmed"]]),
        Verb("submit", allowedBy: [["submit", "submits", "submitting", "submitted"]]),
        Verb("publish", allowedBy: [["publish", "publishes", "publishing", "published"]]),
        Verb("post", allowedBy: [["post", "posts", "posting", "posted"]]),
        Verb("unsubscribe", allowedBy: [["unsubscribe", "unsubscribes", "unsubscribing", "unsubscribed"]]),
        Verb("transfer", allowedBy: [["transfer", "transfers", "transferring", "transferred"]]),
        Verb("place order", allowedBy: [["order", "orders", "ordering", "ordered"]]),
        Verb("empty trash",
             allowedBy: [["empty", "empties", "emptying", "emptied"], ["trash", "bin"]]),
    ]

    /// Every goal word that allows a guarded verb ("send", "sending", "trash"). The task bench rejects a scenario
    /// whose goal says one, so no scenario can stand in for the user's spoken yes.
    static let goalForms = Set(verbs.flatMap { $0.allowedBy.flatMap { $0 } })

    /// Whether the words of a spoken phrase name a guarded verb ("send", "sending", "place order") or the word
    /// "trash", as whole words once punctuation splits them ("send-it" is "send it"). Used to force the spoken yes on
    /// a pack phrase.
    static func namesVerb(_ phraseWords: [String]) -> Bool {
        words(phraseWords.joined(separator: " ")).contains("trash") || verbNamed(phraseWords) != nil
    }

    /// The guarded verb the words of a spoken phrase name ("send", "place order"), else nil; `namesVerb` without "trash".
    static func verbNamed(_ phraseWords: [String]) -> String? {
        let tokens = words(phraseWords.joined(separator: " "))
        return verbs.first { verb in
            let name = mergeCheckOut(verb.name.split(separator: " ").map(String.init))
            // Past forms ("sent", "deleted") name something already done, and "posts" is a noun: neither is a command.
            return name.count == 1 ? tokens.contains { verb.allowedBy[0].contains($0) && !isPast($0) } : contains(tokens, name)
        }?.name
    }

    /// Forms that are not a command: past ("sent"), and third person or plural ("posts", "purchases" are nouns too).
    private static func isPast(_ word: String) -> Bool { word.hasSuffix("ed") || word.hasSuffix("s") || ["sent", "paid", "bought"].contains(word) }

    /// Letters and digits only, so "Send…" and "File > Send" split into words; "check out" is one word, "checkout".
    private static func words(_ text: String) -> [String] {
        let cleaned = String(text.map { $0.isLetter || $0.isNumber ? $0 : " " })
        return mergeCheckOut(CommandGrammar.normalize(cleaned))
    }

    private static func contains(_ words: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, words.count >= phrase.count else { return false }
        return (0...(words.count - phrase.count)).contains { Array(words[$0..<($0 + phrase.count)]) == phrase }
    }

    /// Words that open a new instruction after a comma ("don't delete it, just send it").
    private static let newInstruction: Set<String> = ["just", "instead", "rather", "now", "please"]

    /// Each guarded verb's forms, and the close and quit words of `ShortcutGuard`: a negated form takes back the others.
    private static let families: [Set<String>] = verbs.flatMap(\.allowedBy) + Array(ShortcutGuard.allowWords.values)

    /// The goal's words, minus any word after a negation ("don't send it", "I don't want to send it" do not allow
    /// Send). A negated verb also takes back its forms said before it ("send it. no wait, don't send it yet" allows
    /// nothing: a correction spoken while a task runs is appended to its goal, NH-227). A full stop, "but" or "then"
    /// ends the negation. A comma ends it only when the negated part named no
    /// guarded verb ("no, send it") or a new instruction follows ("don't delete it, just send it"); otherwise it
    /// runs on ("don't delete, send or archive anything").
    static func goalVerbs(_ goal: String) -> Set<String> {
        let negations: Set<String> = ["not", "never", "dont", "doesnt", "didnt", "wont", "cant", "shouldnt", "wouldnt",
                                      "isnt", "cannot", "no", "nor", "without"]
        let breaks: Set<String> = ["but", "then"]
        let verbForms = goalForms
        let plain = goal.replacingOccurrences(of: "\u{2019}", with: "").replacingOccurrences(of: "'", with: "")
        var out = Set<String>()
        for clause in plain.split(whereSeparator: { ".;!?".contains($0) }) {
            var negated = false
            var namedVerb = false
            for (i, part) in clause.split(separator: ",", omittingEmptySubsequences: false).enumerated() {
                let tokens = words(String(part))
                if i > 0, negated, !namedVerb || tokens.first.map(newInstruction.contains) == true { negated = false }
                for word in tokens {
                    if breaks.contains(word) { negated = false } else if negations.contains(word) { negated = true; namedVerb = false }
                    else if negated {
                        if verbForms.contains(word) { namedVerb = true }
                        for family in families where family.contains(word) { out.subtract(family) }
                    }
                    else { out.insert(word) }
                }
            }
        }
        return out
    }

    /// The verbs to confirm before `actions` run ("send", or "send and delete" when one step holds several), or nil
    /// when the step may run. One yes then covers exactly the verbs it was asked about. A press is checked by every
    /// route that reaches a button, in order: its name, its label, a grid cell or label badge, the cursor (where a
    /// move in this step or `cursor`, the real pointer, left it), a point, a drag's end, and Return or Space on the
    /// focused button. A key chord that sends or deletes (`ShortcutGuard.guardedChords`, plus the rows `packs` add) is
    /// asked about like its button, in `app` (nil: the front app is unknown, so every row applies), and a plain Return
    /// in a compose field presses the field's send button.
    public static func held(_ actions: [Action], labels: [Int: UIElementInfo], goal: String,
                            overlay: OverlayState = .none, cursor: CGPoint? = nil,
                            app: String? = nil, packs: PackSet = .builtIns) -> String? {
        held(actions, labels: labels, goal: goal, overlay: overlay, cursor: cursor, shortcuts: ShortcutContext(app: app, packs: packs))
    }

    /// The front app and packs the chord check reads.
    struct ShortcutContext {
        let app: String?
        let packs: PackSet
    }

    /// `held`, with the chord check left out when `shortcuts` is nil (a pack phrase the user says is judged as before).
    static func held(_ actions: [Action], labels: [Int: UIElementInfo], goal: String, overlay: OverlayState = .none,
                     cursor: CGPoint? = nil, shortcuts: ShortcutContext?) -> String? {
        let goalWords = goalVerbs(goal)
        var asked: [String] = []
        var walk = Walk(labels: labels, overlay: overlay, pointer: cursor, app: shortcuts?.app)
        for step in actions {
            // An adapted skill is judged as the action it runs: `app.open` Messages brings Messages forward as
            // `open_app` does, so a Return typed after it is asked about. Other skills pass `SkillGuard` instead.
            var action = step
            if case .skill(let call) = step, case .success(let adapted)? = SkillActions.adapt(call) { action = adapted }
            if case .menuItem(let path, _) = action, MenuMatch.leaf(of: path) == nil {
                if !asked.contains(unnamedMenuItem) { asked.append(unnamedMenuItem) }
                continue
            }
            if let shortcuts, let verb = ShortcutGuard.heldVerb(action, goalWords: goalWords, app: walk.app, packs: shortcuts.packs),
               !asked.contains(verb) {
                asked.append(verb)
            }
            let pressed = walk.step(action)
            // A line break in typed text also presses what Return would, besides the element typed into.
            let alsoPressed = walk.returnPress
            walk.returnPress = nil
            defer { walk.clickedField = nil }
            // An action that may bring another app forward leaves the rest of the step in an app the check cannot see:
            // unknown (every chord row applies), or the app it opened when the guard knows it.
            if shortcuts != nil, !walk.keepsFrontApp(action) {
                walk.switchApp(to: ShortcutGuard.bundleID(opening: action), forward: Walk.bringsAppForward(action))
            }
            var candidates = alsoPressed.map { [words($0)] } ?? []
            if let name = pressed {
                // The executor finds a named target with the click's own lookup (`TargetResolver.lookup`), so the label
                // it means is checked too, and every label an ambiguous name could mean.
                candidates.append(words(name))
                if isNamed(action) { candidates += named(name, in: labels).candidates.map { words($0.title) } }
                // agent-desktop finds an element action's target itself, by exact title then contains.
                if isElementAction(action) { candidates += containing(name, in: labels).map { words($0.title) } }
            }
            for nameWords in candidates {
                for verb in verbs where contains(nameWords, words(verb.name)) && !asked.contains(verb.name) {
                    if !allows(verb, goalWords) { asked.append(verb.name) }
                }
            }
        }
        return asked.isEmpty ? nil : asked.joined(separator: " and ")
    }

    /// The guarded verb in the title of what is about to be pressed that neither the goal allows nor the user confirmed,
    /// else nil. An unknown title (nil) is not held: the before-step check still applied.
    public static func unconfirmed(title: String?, guard press: PressGuard) -> String? {
        guard let title else { return nil }
        let goalWords = goalVerbs(press.goal)
        let titleWords = words(title)
        return verbs.first { verb in
            contains(titleWords, words(verb.name)) && !press.confirmed.contains(verb.name) && !allows(verb, goalWords)
        }?.name
    }

    /// The screen points `actions` press at that are not a known element (NH-217): the points of `pressTargets`.
    public static func pressPoints(_ actions: [Action], labels: [Int: UIElementInfo], overlay: OverlayState = .none,
                                   cursor: CGPoint?) -> [CGPoint] {
        pressTargets(actions, labels: labels, overlay: overlay, cursor: cursor).compactMap { $0.element == nil ? $0.point : nil }
    }

    /// How an action presses something on screen (NH-222). The switch has no default, so a new action cannot compile
    /// without saying how it presses, and the test that walks the click fallbacks reads it.
    public enum PressRoute: Equatable, Sendable {
        /// Presses nothing on screen, or only through its own guarded route (menu items and `click_in` by their title
        /// at press time, tabs and windows by `BrowserTabs.guarded`, keys by `ShortcutGuard`).
        case none
        /// A click, mouse press or release, or drag end: at a point, or on a label or name.
        case press
        /// An element action that clicks the element's centre when agent-desktop cannot act on it.
        case clickFallback
        /// A pointer move: a press only while a button is held (the release lands there).
        case move
    }

    public static func pressRoute(_ action: Action) -> PressRoute {
        switch action {
        case .click, .pressMouse, .releaseMouse, .drag: return .press
        case .setValue, .typeInto, .clearField, .setChecked, .setExpanded, .focusElement: return .clickFallback
        case .moveCursor: return .move
        case .typeText, .pressKey, .scroll, .showGrid, .zoomGrid, .showLabels, .hideOverlay, .setMode, .setSpokenFeedback, .adjustLook,
             .openApp, .openFile, .openURL, .moveWindow, .search, .searchSite, .findOnPage, .wait, .checkMedia, .ignore,
             .look, .selectOption, .scrollTo, .scrollIn, .clickIn, .menuItem, .closeApp, .windowAction, .clipboardSet,
             .readClipboard, .readPage, .readValue, .readNotifications, .dismissNotifications, .waitFor, .closeTab,
             .closeWindow, .selectTab, .goToTab, .closeOtherTabs, .listTabs, .editText, .rewriteText, .media, .volume,
             .system, .skill, .readSelection:
            return .none
        }
    }

    /// One press a step makes, as known before it runs: at a screen point, or on a known element.
    public struct PressTarget: Equatable, Sendable {
        public var point: CGPoint?
        public var element: UIElementInfo?
        public init(point: CGPoint? = nil, element: UIElementInfo? = nil) { self.point = point; self.element = element }
    }

    /// Every press `actions` make (NH-222), following the step's pointer as `held` does: a click at a point, at the
    /// cursor (where a move in the step, or `cursor`, the real pointer, left it) or on a grid cell, a mouse press or
    /// release, a drag's end, and a pointer move while the step holds a button down, as points; a click or drag end on
    /// a label, badge number or name, and an element action with a click fallback, as the elements they may land on
    /// (every element a name could mean, and for an element action every label whose title holds the name, as
    /// agent-desktop's find may pick). The point-click rule judges each before the step runs. A press whose point is
    /// unknown (the pointer is) is left to the press-time check.
    public static func pressTargets(_ actions: [Action], labels: [Int: UIElementInfo], overlay: OverlayState = .none,
                                    cursor: CGPoint?) -> [PressTarget] {
        var walk = Walk(labels: labels, overlay: overlay, pointer: cursor)
        var grid = false
        if case .grid = overlay { grid = true }
        var holding = false
        var out: [PressTarget] = []
        func at(_ p: CGPoint?) { if let p { out.append(PressTarget(point: p)) } }
        func on(_ e: UIElementInfo?) { if let e { out.append(PressTarget(element: e)) } }
        func named(_ name: String, contains: Bool) {
            Self.named(name, in: labels).candidates.forEach(on)
            if contains { containing(name, in: labels).forEach(on) }
        }
        func element(_ t: ElementTarget) {
            switch t {
            case .label(let n): on(labels[n])
            case .named(let name): named(name, contains: true)
            }
        }
        func moved(_ to: MoveTarget) {
            switch to {
            case .point, .relative, .screenCenter: at(walk.point(to))
            case .numbered where grid: at(walk.point(to))
            case .numbered(let n): on(walk.numbered(n))
            case .label(let n): on(labels[n])
            case .element(let name): named(name, contains: false)
            }
        }
        for action in actions {
            switch pressRoute(action) {
            case .press:
                switch action {
                case .click(.point(let p), _, _): at(p)
                case .click(.cursor, _, _), .releaseMouse: at(walk.pointer)
                case .pressMouse: at(walk.pointer); holding = true
                case .click(.numbered(let n), _, _): if grid { at(walk.point(.numbered(n))) } else { on(walk.numbered(n)) }
                case .click(.label(let n), _, _): on(labels[n])
                case .click(.element(let name), _, _): named(name, contains: false)
                case .drag(_, let to): moved(to)
                default: break
                }
                if case .releaseMouse = action { holding = false }
            case .clickFallback:
                switch action {
                case .setValue(let t, _), .typeInto(let t, _), .clearField(let t), .setChecked(let t, _), .setExpanded(let t, _),
                     .focusElement(let t):
                    element(t)
                default: break
                }
            case .move:
                if holding, case .moveCursor(let to) = action { moved(to) }
            case .none: break
            }
            _ = walk.step(action)
        }
        return out
    }

    /// The smallest observed element whose frame holds `point`; nil when none does.
    public static func elementUnder(_ point: CGPoint, in elements: [UIElementInfo]) -> UIElementInfo? {
        elements.filter { $0.frame.contains(point) }.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// What a step has done to the pointer and focus so far, to find the element each press lands on.
    private struct Walk {
        let labels: [Int: UIElementInfo]
        let overlay: OverlayState
        var pointer: CGPoint?
        /// The front app's bundle ID, nil when unknown.
        var app: String?
        /// An earlier action in the step may have brought another app forward: the chord rows then apply everywhere.
        var switched = false
        /// An earlier action did bring an app forward: the labels' focus no longer counts for a Return.
        var returnSwitched = false
        var focusedByStep = false
        var focus: UIElementInfo?

        /// The app a Return is judged in: unchanged by a switch that rarely changes apps (a menu item, a point click),
        /// so those do not make every later Return ask. `returnAppUnknown` marks a real switch to an app the guard cannot
        /// name, where a Return may be Send.
        var returnApp: String?
        var returnAppUnknown = false

        /// `forward`: the action is one that does bring an app forward (`bringsAppForward`), not just one that might.
        /// A switch that only might change apps (a menu item, a click on nothing listed) keeps the focus for the Return
        /// rule, since the cursor usually stays where it was.
        mutating func switchApp(to bundleID: String?, forward: Bool) {
            app = bundleID
            switched = true
            if forward {
                returnApp = bundleID
                returnAppUnknown = bundleID == nil
                returnSwitched = true
                focusedByStep = false
                focus = nil
            }
            if let clickedField {
                focusedByStep = true
                focus = clickedField
            }
        }

        /// Actions that do bring an app forward: opening an app, file, URL or search, a Dock click, a window action on a
        /// named app, quitting an app (whatever is behind comes forward), command-Tab,
        /// command-H, and Space with a modifier (Spotlight and launchers such as Raycast and Alfred), or control-arrow.
        static func bringsAppForward(_ action: Action) -> Bool {
            switch action {
            case .openApp, .openURL, .openFile, .search, .searchSite, .clickIn(.dock, _), .closeApp: return true
            case .windowAction(_, let app, _): return app != nil   // activates the named app
            case .pressKey(let chord):
                let mods = chord.modifiers.subtracting([.function, .shift])
                switch chord.key {
                case .space: return !mods.isEmpty
                case .tab: return mods.contains(.command)
                case .h: return mods.contains(.command)
                case .left, .right, .up, .down: return mods.contains(.control)
                default: return false
                }
            default: return false
            }
        }

        /// What a typed line break pressed in the current action, read and cleared by `held` after each step.
        var returnPress: String?
        /// Whether the last click by point, cursor or grid cell landed on an element of `labels` (the front app's walk).
        var clickHitLabel = false

        /// A click by point, cursor or number: note whether it hit a listed element of the focused window or an open
        /// sheet or menu (a background window may sit under another app's), and focus it when it is a field. After a
        /// switch the listed elements are another app's, so the click counts as neither.
        /// A click on a background window's field brings that window forward with the cursor in the field: the chord
        /// rows then apply everywhere, but a Return is still judged against the field (kept through `switchApp`).
        mutating func clicked(_ e: UIElementInfo?) {
            clickHitLabel = !switched && e.map { $0.surface != .otherWindow } == true
            guard !returnSwitched, let e else { return }
            focusIfField(e)
            if !clickHitLabel, Walk.isField(e) { clickedField = e }
        }

        /// A field a click in this action focused, kept through the switch it may cause.
        var clickedField: UIElementInfo?

        /// What a plain Return (a key press or a typed line break) presses now: the focused button; the compose target of
        /// the focused field; Send when focus is unknown in an app whose field sends on Return, or in an app the step
        /// brought forward that the guard cannot name (fail closed); else nil.
        func returnTarget() -> String? {
            let sendsOnReturn = returnApp.map(ShortcutGuard.returnSendsApps.contains) ?? returnAppUnknown
            if focusedByStep {
                guard let focus else { return sendsOnReturn ? "send" : nil }
                if Walk.isField(focus) { return composeTarget(focus) ?? focus.title }
                return sendsOnReturn ? focus.title + " / send" : focus.title
            }
            let listed = labels.keys.sorted().compactMap { labels[$0] }.filter { $0.states.contains("focused") }
            // A focused button is checked even after a switch (asking too often is the safe side); a field is not once
            // another app came forward.
            // In an app whose field sends on Return, the snapshot's focus may be stale, so Send is asked about too.
            if let button = listed.first(where: { $0.role.lowercased().contains("button") }) {
                return sendsOnReturn ? button.title + " / send" : button.title
            }
            if !returnSwitched, let field = listed.first(where: Walk.isField) { return composeTarget(field) }
            // With no known field, any possible switch may have put the cursor in a message box.
            return (switched || listed.isEmpty) && sendsOnReturn ? "send" : nil
        }

        /// Actions that act inside the app in front and cannot bring another one forward. Anything else may: opening an
        /// app, file or URL, a click at a point, the cursor or a grid cell, a menu item, a `click_in`, and any chord with
        /// command or control outside a short list of in-app editing chords (command-Space, command-H, command-Tab and
        /// control-arrow all switch).
        func keepsFrontApp(_ action: Action) -> Bool {
            switch action {
            case .pressKey(let chord):
                if Walk.bringsAppForward(action) { return false }
                let mods = chord.modifiers.subtracting([.function, .shift])
                if mods.isEmpty || mods == [.option] { return true }
                return mods == [.command] && Walk.inAppCommandKeys.contains(chord.key)
            // A click on a point, the cursor or a grid cell that lands on an element of the front app's walk stays there.
            case .click(.numbered, _, _): if case .grid = overlay { return clickHitLabel } else { return true }
            case .click(.point, _, _), .click(.cursor, _, _): return clickHitLabel
            case .click(.label, _, _), .click(.element, _, _): return true
            case .typeText, .moveCursor, .scroll, .wait, .showGrid, .zoomGrid, .showLabels, .hideOverlay, .setValue, .typeInto,
                 .clearField, .selectOption, .setChecked, .setExpanded, .focusElement, .scrollTo, .scrollIn, .clipboardSet,
                 .readClipboard, .readPage, .readValue, .findOnPage, .waitFor, .checkMedia, .editText, .rewriteText, .look,
                 .listTabs:
                return true
            default: return false
            }
        }

        /// Command chords that edit or move inside the app in front (select all, copy, paste, cut, undo, find, bold, the
        /// address bar, a quick switcher, a new tab or note, line and word moves).
        static let inAppCommandKeys: Set<Key> = [.a, .c, .v, .x, .z, .f, .g, .b, .i, .u, .l, .k, .t, .n, .s, .left, .right, .up, .down,
                                                 .delete, .forwardDelete, .return]

        init(labels: [Int: UIElementInfo], overlay: OverlayState, pointer: CGPoint?, app: String? = nil) {
            self.labels = labels
            self.overlay = overlay
            self.pointer = pointer
            self.app = app
            returnApp = app
        }

        /// A click or typing into a text field moves focus there, as `focus` does.
        mutating func focusIfField(_ e: UIElementInfo?) {
            guard let e, Walk.isField(e) else { return }
            focusedByStep = true
            focus = e
        }

        /// A text field or text area (native `AXTextField`, agent-desktop `textfield`), not a search field.
        static func isField(_ e: UIElementInfo) -> Bool {
            var role = e.role.lowercased()
            if role.hasPrefix("ax") { role.removeFirst(2) }
            return ["textfield", "textarea"].contains(role) && !words(e.title).contains("search")
        }

        /// What a plain Return in a compose field presses: Send in an app whose message field sends on Return, else
        /// the first guarded button within 80 points of the field on both axes. Nil when neither.
        func composeTarget(_ field: UIElementInfo) -> String? {
            if let returnApp, ShortcutGuard.returnSendsApps.contains(returnApp) { return "send" }
            let reach: CGFloat = 80
            func near(_ b: CGRect) -> Bool {
                let a = field.frame
                guard a != .zero, b != .zero else { return false }
                return max(0, b.minX - a.maxX, a.minX - b.maxX) <= reach && max(0, b.minY - a.maxY, a.minY - b.maxY) <= reach
            }
            return labels.keys.sorted().compactMap { labels[$0] }.first { e in
                e.role.lowercased().contains("button") && near(e.frame)
                    && verbs.contains { IrreversibleGuard.contains(words(e.title), words($0.name)) }
            }?.title
        }

        func under(_ p: CGPoint?) -> UIElementInfo? { p.flatMap { elementUnder($0, in: Array(labels.values)) } }

        /// The element a grid cell or label badge number points at; the request's own label when nothing is shown.
        func numbered(_ n: Int) -> UIElementInfo? {
            switch overlay {
            case .none: return labels[n]
            case .labels(let shown): return shown[n]
            case .grid(let g): return under(g.center(of: n))
            }
        }

        func element(_ t: MoveTarget) -> UIElementInfo? {
            switch t {
            case .label(let n): return labels[n]
            case .numbered(let n): return numbered(n)
            case .point(let p): return under(p)
            case .relative(let dx, let dy): return under(pointer.map { CGPoint(x: $0.x + CGFloat(dx), y: $0.y + CGFloat(dy)) })
            case .element, .screenCenter: return nil
            }
        }

        func point(_ t: MoveTarget) -> CGPoint? {
            switch t {
            case .point(let p): return p
            case .relative(let dx, let dy): return pointer.map { CGPoint(x: $0.x + CGFloat(dx), y: $0.y + CGFloat(dy)) }
            case .numbered(let n):
                if case .grid(let g) = overlay { return g.center(of: n) }
                return centre(numbered(n))
            case .label(let n): return centre(labels[n])
            case .element(let name): return centre(named(name, in: labels).element)
            case .screenCenter: return nil
            }
        }

        private func centre(_ e: UIElementInfo?) -> CGPoint? {
            guard let f = e?.frame, f != .zero else { return nil }
            return CGPoint(x: f.midX, y: f.midY)
        }

        /// What the user would call the thing the action presses (nil: it presses nothing named); moves the simulated
        /// pointer and focus as the action would.
        mutating func step(_ action: Action) -> String? {
            switch action {
            case .click(.label(let n), _, _): pointer = centre(labels[n]) ?? pointer; focusIfField(labels[n]); return labels[n]?.title
            case .click(.numbered(let n), _, _):
                let e = numbered(n)
                pointer = point(.numbered(n)) ?? pointer
                clicked(e)
                return e?.title
            case .click(.element(let name), _, _):
                focusIfField(named(name, in: labels).element)
                return name
            case .clickIn(_, let name): return name
            // A line break in typed text is a Return key press (`TextSegmenter`).
            case .typeText(let text) where breaksLine(text): returnPress = returnTarget(); return nil
            case .typeInto(.label(let n), let text):
                focusIfField(labels[n])
                if breaksLine(text) { returnPress = returnTarget() }
                return nil
            case .click(.cursor, _, _): let e = under(pointer); clicked(e); return e?.title
            case .releaseMouse: return under(pointer)?.title
            case .click(.point(let p), _, _): pointer = p; let e = under(p); clicked(e); return e?.title
            case .menuItem(let path, _): return MenuMatch.leaf(of: path)
            case .setValue(.label(let n), let text):
                if breaksLine(text) { focusIfField(labels[n]); returnPress = returnTarget() }
                return labels[n]?.title
            case .typeInto(.named(let name), let text), .setValue(.named(let name), let text):
                if case .typeInto = action { focusIfField(named(name, in: labels).element) }
                if breaksLine(text) { focusIfField(named(name, in: labels).element); returnPress = returnTarget() }
                return name
            case .selectOption(.named(let name), _), .setChecked(.named(let name), _): return name
            // Moving the cursor or focus onto the button is the first half of pressing it (click at the cursor, Return, Space).
            case .moveCursor(let target):
                let name: String?
                switch target {
                case .label(let n): name = labels[n]?.title
                case .element(let name2): name = name2
                default: name = nil
                }
                pointer = point(target)
                return name
            case .focusElement(let target):
                focusedByStep = true
                switch target {
                case .label(let n): focus = labels[n]; return labels[n]?.title
                case .named(let name): focus = named(name, in: labels).element; return name
                }
            // A drag released on a button presses it.
            case .drag(_, let to):
                let name: String?
                if case .element(let named) = to { name = named } else { name = element(to)?.title }
                pointer = point(to)
                return name
            case .pressKey(let chord) where chord.key == .return || (chord.key == .space && chord.modifiers.isEmpty):
                // A plain Return in a compose field presses its send button (a chat app's field sends on Return).
                if chord.key == .return, chord.modifiers.subtracting([.function]).isEmpty { return returnTarget() }
                if focusedByStep { return focus?.title }
                return labels.keys.sorted().compactMap { labels[$0] }
                    .first { $0.states.contains("focused") && $0.role.lowercased().contains("button") }?.title
            default: return nil
            }
        }
    }

    /// A line break, or U+0003 (Enter), which AppKit binds to `insertNewline:` like Return.
    private static func breaksLine(_ text: String) -> Bool {
        text.contains { $0 == "\n" || $0 == "\r" || $0 == "\r\n" || $0 == "\u{3}" }
    }

    private static func allows(_ verb: Verb, _ goalWords: Set<String>) -> Bool {
        verb.allowedBy.allSatisfy { !$0.isDisjoint(with: goalWords) }
    }

    /// Whether the goal's words allow the verb called `name`; a name that is not a guarded verb allows nothing.
    static func allows(verbNamed name: String, goalWords: Set<String>) -> Bool {
        verbs.first { $0.name == name }.map { allows($0, goalWords) } ?? false
    }

    /// What a menu title with no name in it ("", ">", " > ") is called when it is held: the executor has nothing to
    /// match, so a pack or model step may not carry one.
    private static let unnamedMenuItem = "unnamed menu item"

    /// The verb a short menu title could press at run time, nil when none. Only the last non-empty part of the path
    /// counts (`MenuMatch.leaf`), since that is what the executor matches. Menu items are found by words (a prefix of the title's words, then any
    /// title holding every spoken word), so "Empty" can press "Empty Trash…". A title is held when its plain form is
    /// part of a guarded verb's name ("Emp", "rash"), or each of its words, as `MenuMatch.fold` splits them ("check
    /// out" is one word, "checkout"), starts a word of the name ("Empty", "Plac", "Check"), and the goal does not
    /// allow that verb.
    public static func namesLoosely(title: String, goal: String) -> String? {
        guard let leaf = MenuMatch.leaf(of: title) else { return unnamedMenuItem }
        let plain = MenuMatch.plain(leaf)
        let titleWords = mergeCheckOut(MenuMatch.fold(leaf))
        guard !titleWords.isEmpty else { return nil }
        let goalWords = goalVerbs(goal)
        return verbs.first { verb in
            let nameWords = mergeCheckOut(MenuMatch.fold(verb.name))
            let loose = verb.name.contains(plain) || titleWords.allSatisfy { w in nameWords.contains { $0.hasPrefix(w) } }
            return loose && !allows(verb, goalWords)
        }?.name
    }

    private static func mergeCheckOut(_ words: [String]) -> [String] {
        var out: [String] = []
        for word in words {
            if word == "out", out.last == "check" { out[out.count - 1] = "checkout" } else { out.append(word) }
        }
        return out
    }

    /// What a name means among the labels, in number order: the click's own lookup (NH-217), so the guard and the click
    /// cannot disagree about the element.
    static func named(_ name: String, in labels: [Int: UIElementInfo]) -> NameLookup {
        TargetResolver.lookup(name, in: labels.keys.sorted().compactMap { labels[$0] }, labels: labels)
    }

    /// An action on an element by name that agent-desktop resolves with its own find (exact title, then contains).
    private static func isElementAction(_ action: Action) -> Bool {
        switch action {
        case .focusElement(.named), .setValue(.named, _), .selectOption(.named, _), .typeInto(.named, _), .setChecked(.named, _): return true
        default: return false
        }
    }

    /// The labels whose title holds `name` (any case): what agent-desktop's contains step may pick.
    private static func containing(_ name: String, in labels: [Int: UIElementInfo]) -> [UIElementInfo] {
        let q = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return q.isEmpty ? [] : labels.keys.sorted().compactMap { labels[$0] }.filter { $0.title.lowercased().contains(q) }
    }

    private static func isNamed(_ action: Action) -> Bool {
        switch action {
        case .click(.element, _, _), .clickIn, .moveCursor(.element), .drag(_, .element), .focusElement(.named), .setValue(.named, _), .selectOption(.named, _),
             .typeInto(.named, _), .setChecked(.named, _): return true
        default: return false
        }
    }
}

/// Whether a spoken reply to "say yes to <verb>" is a yes. Only "yes", "confirm" and "do it" count, with "please"
/// before or after; "yeah", "sure" or a yes with more words after it do not, so a stray word cannot confirm a payment.
public enum ConfirmAnswer {
    /// How long a step held for a spoken yes waits for the answer.
    public static let timeout: Duration = .seconds(30)

    /// `attention` is the configured attention word: when one is set, the reply must start with it.
    public static func isYes(_ transcript: String, attention: AttentionGate = .off) -> Bool {
        var text = transcript
        // With an attention word set, a yes needs it: a "yes" from a TV or another room must not press Send.
        switch attention.check(transcript) {
        case .addressed(let rest): text = rest
        case .off: break
        case .wordOnly, .notAddressed: return false
        }
        var words = CommandGrammar.normalize(text)
        if words.first == "please" { words.removeFirst() }
        if words.last == "please" { words.removeLast() }
        return ["yes", "confirm", "do it"].contains(words.joined(separator: " "))
    }
}
