import Foundation

/// Payload-free description of actions, safe for persistent public logs: action kinds and typed-text length
/// only. Never includes typed text, element names, app names or key names.
public enum ActionSummary {
    public static func kinds(_ actions: [Action]) -> String {
        "[" + actions.map(kind).joined(separator: ", ") + "]"
    }

    public static func kind(_ action: Action) -> String {
        switch action {
        case .typeText(let t): "typeText(len=\(t.count))"
        case .pressKey: "pressKey"
        case .click: "click"
        case .pressMouse: "pressMouse"
        case .releaseMouse: "releaseMouse"
        case .moveCursor: "moveCursor"
        case .scroll: "scroll"
        case .showGrid: "showGrid"
        case .zoomGrid: "zoomGrid"
        case .showLabels: "showLabels"
        case .hideOverlay: "hideOverlay"
        case .setMode(let m): "setMode(\(m.rawValue))"
        case .setSpokenFeedback(let level): "setSpokenFeedback(\(level.rawValue))"
        case .adjustLook(let change): "adjustLook(\(change))"
        case .openApp: "openApp"
        case .openFile: "openFile"
        case .openURL: "openURL"
        case .moveWindow(let p): "moveWindow(\(p.rawValue))"
        case .search(let q): "search(len=\(q.count))"
        case .searchSite(let q, let site): "searchSite(len=\(q.count), site=\(site))"
        case .findOnPage(let w, let move): "findOnPage(len=\(w.count), movePointer=\(move))"
        case .wait: "wait"
        case .checkMedia: "checkMedia"
        case .ignore: "ignore"
        case .setValue(_, let t): "setValue(len=\(t.count))"
        case .typeInto(_, let t): "typeInto(len=\(t.count))"
        case .clearField: "clearField"
        case .selectOption: "selectOption"
        case .setChecked: "setChecked"
        case .setExpanded: "setExpanded"
        case .focusElement: "focusElement"
        case .scrollTo: "scrollTo"
        case .scrollIn: "scrollIn"
        case .drag: "drag"
        case .clickIn(let s, _): "clickIn(\(s.rawValue))"
        case .menuItem: "menuItem"
        case .closeApp: "closeApp"
        case .windowAction(let op, _, _): "windowAction(\(op.rawValue))"
        case .clipboardSet(let t): "clipboardSet(len=\(t.count))"
        case .readClipboard: "readClipboard"
        case .readPage: "readPage"
        case .readValue: "readValue"
        case .readNotifications: "readNotifications"
        case .dismissNotifications: "dismissNotifications"
        case .waitFor(let c, _): "waitFor(\(Self.waitKind(c)))"
        case .closeTab(let n): "closeTab(\(n))"
        case .closeWindow(let n): "closeWindow(\(n))"
        case .selectTab(let n): "selectTab(\(n))"
        case .goToTab: "goToTab"
        case .closeOtherTabs: "closeOtherTabs"
        case .listTabs: "listTabs"
        case .editText: "editText"
        case .rewriteText: "rewriteText"
        case .readSelection: "readSelection"
        case .media: "media"
        case .volume: "volume"
        case .system: "system"
        case .skill(let call): "skill(\(SkillRejection.clean(call.name)))"
        case .look: "look"
        }
    }

    /// A plain-words verb for the corner panel ("clicking"). Payload-free, like `kind`: never the text, address,
    /// search words or names.
    public static func verb(_ action: Action) -> String {
        switch action {
        case .typeText, .typeInto: "typing"
        case .skill: "working"
        case .pressKey: "pressing keys"
        case .click, .clickIn, .pressMouse, .releaseMouse, .setChecked, .setExpanded, .focusElement: "clicking"
        case .moveCursor: "moving the pointer"
        case .scroll, .scrollTo, .scrollIn, .findOnPage: "scrolling"
        case .showGrid, .zoomGrid: "showing the grid"
        case .showLabels: "showing numbers"
        case .hideOverlay: "hiding overlays"
        case .setMode: "switching mode"
        case .setSpokenFeedback: "changing spoken feedback"
        case .adjustLook: "changing the pointer or overlay"
        case .openApp: "opening an app"
        case .openFile: "opening a file"
        case .openURL: "opening a page"
        case .search, .searchSite: "searching"
        case .moveWindow, .windowAction: "moving a window"
        case .closeApp: "closing an app"
        case .setValue, .clearField: "filling in a field"
        case .selectOption, .menuItem: "picking from a menu"
        case .drag: "dragging"
        case .closeTab: "closing a tab"
        case .closeWindow: "closing a window"
        case .selectTab, .goToTab: "switching tabs"
        case .closeOtherTabs: "closing tabs"
        case .listTabs: "listing tabs"
        case .editText: "editing text"
        case .rewriteText: "rewriting text"
        case .readSelection: "reading aloud"
        case .media: "controlling media"
        case .volume: "changing the volume"
        case .system: "using a system control"
        case .clipboardSet, .readClipboard: "using the clipboard"
        case .readValue, .readNotifications, .dismissNotifications, .checkMedia, .look, .readPage: "reading the screen"
        case .wait, .waitFor, .ignore: "waiting"
        }
    }

    static func waitKind(_ c: WaitCondition) -> String {
        switch c {
        case .text: "text"
        case .window: "window"
        case .event: "event"
        case .menu: "menu"
        case .menuClosed: "menu_closed"
        case .element: "element"
        case .mediaPlaying: "media_playing"
        }
    }
}
