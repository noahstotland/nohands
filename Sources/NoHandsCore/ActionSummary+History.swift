import Foundation

/// The title and role a label number had on the screen a step acted on, so History can name it after the numbers change.
public struct TargetName: Equatable, Sendable {
    public var title: String
    public var role: String
    public init(title: String, role: String) { self.title = title; self.role = role }
}

extension ActionSummary {
    static let targetLimit = 40

    /// The actions for the model's History (NH-194): each one's schema kind and what it was aimed at (element title and
    /// role, key chord, a URL's host, app, menu path, surface), so the model knows what it already did. Typed, searched,
    /// set and clipboard text appears as its length only. It holds element and app names, so unlike `kinds` it is for
    /// the intent request only, never a public log. `targets` maps the label numbers on the step's screen.
    public static func described(_ actions: [Action], targets: [Int: TargetName]) -> String {
        "[" + actions.map { described($0, targets: targets) }.joined(separator: ", ") + "]"
    }

    static func described(_ action: Action, targets: [Int: TargetName]) -> String {
        func quoted(_ s: String) -> String {
            "\"" + ClaudeRequestBuilder.screenText(s, limit: targetLimit) + "\""
        }
        func label(_ n: Int) -> String {
            guard let t = targets[n], !t.title.isEmpty else { return "label \(n)" }
            var role = ClaudeRequestBuilder.screenText(t.role, limit: 20).lowercased()
            if role.hasPrefix("ax") { role.removeFirst(2) }
            return quoted(t.title) + (role.isEmpty ? "" : " \(role)")
        }
        func element(_ t: ElementTarget) -> String {
            switch t { case .label(let n): label(n); case .named(let s): quoted(s) }
        }
        func click(_ t: ClickTarget) -> String {
            switch t {
            case .cursor: "at the pointer"
            case .numbered(let n): "number \(n)"
            case .label(let n): label(n)
            case .element(let s): quoted(s)
            case .point(let p): "at \(Int(p.x)),\(Int(p.y))"
            }
        }
        func move(_ t: MoveTarget) -> String {
            switch t {
            case .numbered(let n): "number \(n)"
            case .label(let n): label(n)
            case .element(let s): quoted(s)
            case .point(let p): "\(Int(p.x)),\(Int(p.y))"
            case .relative(let dx, let dy): "by \(dx),\(dy)"
            case .screenCenter: "screen center"
            }
        }
        func chars(_ s: String) -> String { "(\(s.count) chars)" }
        func app(_ name: String?) -> String { name.map { " in " + quoted($0) } ?? "" }
        switch action {
        case .typeText(let t): return "type_text \(chars(t))"
        case .pressKey(let chord): return "press_key \(chordText(chord))"
        case .click(let t, let button, let count):
            let extra = [button == .left ? nil : button.rawValue, count == 1 ? nil : "\(count)x"].compactMap { $0 }
            return "click \(click(t))" + (extra.isEmpty ? "" : " (\(extra.joined(separator: ", ")))")
        case .pressMouse(let b): return "press_mouse \(b.rawValue)"
        case .releaseMouse(let b): return "release_mouse \(b.rawValue)"
        case .moveCursor(let t): return "move_cursor \(move(t))"
        case .scroll(let d, let amount): return "scroll \(d.rawValue) \(amount)"
        case .showGrid: return "show_grid"
        case .zoomGrid(let n): return "zoom_grid \(n)"
        case .showLabels: return "show_labels"
        case .hideOverlay: return "hide_overlay"
        case .setMode(let m): return "set_mode \(m.rawValue)"
        case .setSpokenFeedback(let level): return "set_spoken_feedback \(level.rawValue)"
        case .adjustLook(let change): return "adjust_look \(change)"
        case .openApp(let name): return "open_app \(quoted(name))"
        case .openFile(let request):
            // The words of a file name are the user's, like typed text: only the kind or folder is shown.
            switch request {
            case .folder(let f): return "open_file folder \(f.rawValue)"
            case .named(let words, let kind): return "open_file \(kind.rawValue) \(chars(words))"
            case .recent(let kind): return "open_file newest \(kind.rawValue)"
            }
        case .openURL(let url, let browser):
            return "open_url " + (RouteMemory.host(of: url.absoluteString).map(quoted) ?? "(no site)") + app(browser)
        case .moveWindow(let p): return "move_window \(p.rawValue)"
        case .search(let q): return "search \(chars(q))"
        case .searchSite(let q, let site): return "search_site \(quoted(site)) \(chars(q))"
        case .findOnPage(let w, _): return "find \(chars(w))"
        case .wait(let ms): return "wait \(ms)ms"
        case .checkMedia: return "check_media"
        case .ignore: return "ignore"
        case .setValue(let t, let v): return "set_value \(element(t)) \(chars(v))"
        case .typeInto(let t, let v): return "type_into \(element(t)) \(chars(v))"
        case .clearField(let t): return "clear \(element(t))"
        case .selectOption(let t, let option): return "select \(quoted(option)) in \(element(t))"
        case .setChecked(let t, let on): return "\(on == nil ? "toggle" : on == true ? "check" : "uncheck") \(element(t))"
        case .setExpanded(let t, let open): return "\(open ? "expand" : "collapse") \(element(t))"
        case .focusElement(let t): return "focus \(element(t))"
        case .scrollTo(let t): return "scroll_to \(element(t))"
        case .scrollIn(let t, let d, let amount): return "scroll_element \(element(t)) \(d.rawValue) \(amount)"
        case .drag(let from, let to): return "drag \(move(from)) to \(move(to))"
        case .clickIn(let surface, let name): return "click_in \(surface.rawValue) \(quoted(name))"
        case .menuItem(let path, _): return "menu_item \(quoted(path))"
        case .closeApp(let name): return "close_app \(quoted(name))"
        case .windowAction(let op, let name, _): return "window \(op.rawValue)" + app(name)
        case .clipboardSet(let t): return "clipboard_set \(chars(t))"
        case .readClipboard: return "read_clipboard"
        case .readPage: return "read_page"
        case .readValue(let t): return "read_value \(element(t))"
        case .readNotifications: return "read_notifications"
        case .dismissNotifications(let name): return "dismiss_notifications" + app(name)
        case .waitFor(let c, let ms): return "wait_for \(waitKind(c)) \(ms)ms"
        case .closeTab(let n): return "close_tab \(n)"
        case .closeWindow(let n): return "close_window \(n)"
        case .selectTab(let n): return "select_tab \(n)"
        // Grammar-only actions: the model never sends them, so the kind is enough.
        case .goToTab: return "go_to_tab"
        case .closeOtherTabs: return "close_other_tabs"
        case .listTabs: return "list_tabs"
        case .editText: return "edit_text"
        case .rewriteText: return "rewrite_text"
        case .readSelection: return "read_selection"
        case .media: return "media"
        case .volume: return "volume"
        case .system: return "system"
        // The skill's name only: its fields are the user's words.
        case .skill(let call): return "skill \(SkillRejection.clean(call.name))"
        case .look: return "look"
        }
    }

    /// `command+shift+l`: modifiers in a fixed order, then the key.
    static func chordText(_ chord: KeyChord) -> String {
        (Modifier.allCases.filter(chord.modifiers.contains).map(\.rawValue) + [chord.key.rawValue]).joined(separator: "+")
    }
}
