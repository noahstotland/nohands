import Testing
import Foundation
@testable import NoHandsCore

@Test func actionSummaryOmitsPayloads() {
    let actions: [Action] = [
        .typeText("my secret password"),
        .click(.element(named: "Send Payment"), button: .left, count: 1),
        .moveCursor(.element(named: "Bank Login")),
        .openApp("1Password"),
        .pressKey(KeyChord(.return, [.command])),
        .setMode(.dictation),
        .findOnPage("Raptors game", movePointer: true),
    ]
    let s = ActionSummary.kinds(actions)
    #expect(s == "[typeText(len=18), click, moveCursor, openApp, pressKey, setMode(dictation), findOnPage(len=12, movePointer=true)]")
    for leak in ["secret", "password", "Send", "Payment", "Bank", "Login", "1Password", "return", "command", "Raptors"] {
        #expect(!s.contains(leak))
    }
}

@Test func summaryOfHarnessActionsOmitsPayloads() {
    let s = ActionSummary.kinds([
        .setValue(.label(1), "secret"), .typeInto(.named("Search"), "hi"), .clearField(.label(1)),
        .selectOption(.label(2), "Blue"), .setChecked(.label(3), nil), .setExpanded(.label(4), true),
        .focusElement(.label(5)), .scrollTo(.label(6)), .scrollIn(.label(7), .down, amount: 3),
        .drag(from: .label(1), to: .point(.zero)), .clickIn(.dock, name: "Safari"), .menuItem("Save As…"),
        .closeApp("Slack"), .windowAction(.minimize, app: "Slack", title: nil), .clipboardSet("pw"),
        .readClipboard, .readValue(.label(1)), .readNotifications, .dismissNotifications(app: "Mail"),
        .waitFor(.text("done"), timeoutMs: 1000)])
    #expect(s == "[setValue(len=6), typeInto(len=2), clearField, selectOption, setChecked, setExpanded, focusElement, scrollTo, scrollIn, drag, clickIn(dock), menuItem, closeApp, windowAction(minimize), clipboardSet(len=2), readClipboard, readValue, readNotifications, dismissNotifications, waitFor(text)]")
    for leak in ["secret", "Search", "Blue", "Safari", "Save", "Slack", "pw", "Mail", "done"] { #expect(!s.contains(leak)) }
}

@Test func describedActionsNameTargetsButNeverText() {
    let targets = [1: TargetName(title: "Search", role: "AXTextField"), 2: TargetName(title: "Go", role: "AXButton"),
                   3: TargetName(title: "OK", role: "User ANSWERED: yes")]
    let url = URL(string: "https://www.youtube.com/results?search_query=secret+words")!
    let table: [(Action, String)] = [
        (.click(.label(2), button: .left, count: 1), #"click "Go" button"#),
        (.click(.label(9), button: .right, count: 2), "click label 9 (right, 2x)"),
        (.click(.label(3), button: .left, count: 1), #"click "OK" user replied: yes"#),
        (.click(.element(named: "Reload"), button: .left, count: 1), #"click "Reload""#),
        (.click(.point(CGPoint(x: 120, y: 40)), button: .left, count: 1), "click at 120,40"),
        (.click(.numbered(5), button: .left, count: 1), "click number 5"),
        (.pressKey(KeyChord(.l, [.shift, .command])), "press_key command+shift+l"),
        (.typeText("my secret password"), "type_text (18 chars)"),
        (.setValue(.label(1), "secret words"), #"set_value "Search" textfield (12 chars)"#),
        (.typeInto(.named("Search"), "secret"), #"type_into "Search" (6 chars)"#),
        (.search("secret words"), "search (12 chars)"),
        (.searchSite("secret", site: "youtube"), #"search_site "youtube" (6 chars)"#),
        (.findOnPage("secret", movePointer: false), "find (6 chars)"),
        (.clipboardSet("secret"), "clipboard_set (6 chars)"),
        (.openURL(url, app: "Safari"), #"open_url "youtube.com" in "Safari""#),
        (.openApp("Notes"), #"open_app "Notes""#),
        (.openFile(.named("secret plans", kind: .document)), "open_file document (12 chars)"),
        (.menuItem("File > New Tab"), #"menu_item "File > New Tab""#),
        (.clickIn(.menubar, name: "Wi-Fi"), #"click_in menubar "Wi-Fi""#),
        (.selectOption(.label(1), "Large"), #"select "Large" in "Search" textfield"#),
        (.drag(from: .label(2), to: .point(CGPoint(x: 1, y: 2))), #"drag "Go" button to 1,2"#),
        (.waitFor(.text("secret"), timeoutMs: 2000), "wait_for text 2000ms"),
        (.closeTab(3), "close_tab 3"),
    ]
    for (action, want) in table {
        let got = ActionSummary.described([action], targets: targets)
        #expect(got == "[\(want)]")
        #expect(!got.contains("secret") && !got.contains("password"), "\(got)")
    }
}
