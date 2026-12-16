import Testing
import CoreGraphics
import Foundation
@testable import NoHandsCore

private func element(_ title: String, id: Int = 0) -> UIElementInfo {
    UIElementInfo(id: id, frame: CGRect(x: 0, y: 0, width: 10, height: 10), title: title, role: "AXLink")
}

@Test func misreadIsOnlyANameThatFoundNothing() {
    let goTo: [Action] = [.pressKey(KeyChord(.l, [.command])), .typeText("the website channel"), .pressKey(KeyChord(.return))]
    let said = ["please", "go", "to", "the", "website", "channel"]
    #expect(Misread.beforeRunning(goTo, phrase: said, browserInFront: { false }) == Misread(.address, "the website channel"))
    #expect(Misread.beforeRunning(goTo, phrase: said, browserInFront: { true }) == nil)   // a browser has an address bar
    #expect(Misread.beforeRunning(goTo, phrase: ["open", "website"], browserInFront: { false }) == nil)   // a pack's fixed text
    #expect(Misread.beforeRunning([.typeText("hello"), .pressKey(KeyChord(.return))], phrase: said, browserInFront: { false }) == nil)

    let click = Action.click(.element(named: "website channel"), button: .right, count: 1)
    let rows: [(actions: [Action], failure: String, want: Misread?)] = [
        ([.openApp("the website channel")], "no app named the website channel", Misread(.app, "the website channel")),
        ([click], "no element named 'website channel'", Misread(.element, "website channel", button: .right)),
        ([.goToTab(.named("pins"))], "no browser in front", Misread(.tab, "pins")),
        ([.goToTab(.named("gmail"))], "no tab called gmail", Misread(.tab, "gmail")),
        // Not a miss: the thing was found, or the failure is about something else, or more than the name ran.
        ([click], "more than one element sounds like 'website channel': say its label number", nil),
        ([.openApp("safari")], "app did not come to front", nil),
        ([.goToTab(.number(9))], "only 3 tabs", nil),
        ([.openApp("nope"), .typeText("x")], "no app named nope", nil),
        ([.menuItem("save as", exact: false)], "no menu item called save as", nil),
    ]
    for r in rows { #expect(Misread.afterFailure(r.actions, failure: r.failure) == r.want, "\(r.actions) \(r.failure)") }
}

@Test func misreadFindsTheOneElementOfThatName() {
    let sidebar = ["general", "inbound-leads", "website-redesign", "# website", "Send now", "Pins"].enumerated().map { element($0.element, id: $0.offset) }
    let rows: [(name: String, on: [UIElementInfo], want: String?)] = [
        ("the website channel", sidebar, "# website"),                   // determiner and kind word dropped, "#" is no word
        ("my inbound leads", sidebar, "inbound-leads"),
        ("pins", sidebar, "Pins"),
        ("the website channel", [element("website channel"), element("website")], "website channel"),   // the most literal title first
        ("the website channel", [element("website, 2 unread"), element("general")], "website, 2 unread"),   // one title starts with it
        ("the website channel", [element("website redesign"), element("website launch")], nil),             // two do: the model's
        ("the web channel", sidebar, nil),                               // part of a word is no match
        ("the marketing channel", sidebar, nil),
        ("the send now button", sidebar, nil),                           // a send is never clicked on a guess
        ("the channel", sidebar, nil),
        ("a new chrome window", [element("New Chrome available")], nil),   // a thing to make is not the title that starts like it
    ]
    for r in rows {
        #expect(Misread(.app, r.name).onScreen(r.on)?.title == r.want, "\(r.name)")
    }
    // Equal titles: the first in walk order, as `click <name>` picks.
    #expect(Misread(.app, "general").onScreen([element("General", id: 1), element("general", id: 2)])?.id == 1)
    #expect(Misread(.element, "website channel", button: .right, count: 2).click(element("# website"))
            == [.click(.element(named: "# website"), button: .right, count: 2)])
}

@Test func misreadTellsTheModelWhatWasTriedAndWhatIsRelated() {
    let screen = ["aws-alerts", "general", "context-engine-sync-alerts", "Sync Alerts", "the board"].map { element($0) }
    // Titles with every word of the name; failing that, titles with one. Kind words and determiners never count.
    #expect(Misread(.app, "the sync alerts").noting(screen).related?.map(\.title) == ["context-engine-sync-alerts", "Sync Alerts"])
    #expect(Misread(.app, "the alerts board").noting(screen).related?.map(\.title) == ["aws-alerts", "context-engine-sync-alerts", "Sync Alerts"])
    #expect(Misread(.app, "the marketing channel").noting(screen).related == [])

    var request = StepRequest(oneShot: "open the sync alerts", context: IntentContext(frontmostApp: "Slack", mode: .command, labeledElements: []))
    let plain = ClaudeRequestBuilder.userMessage(request: request)
    request.misread = Misread(.app, "the \"sync\"\nalerts").noting(screen)
    let noted = ClaudeRequestBuilder.userMessage(request: request)
    #expect(!plain.contains("Note:"))                                                     // every other request is unchanged
    #expect(noted.contains("Step: 1 of 12\nNote: these words were first taken for an app called \"the \"sync\" alerts\""))
    #expect(noted.contains("Elements 1 to 2 in the list"))
    request.step = 2                                                                      // a later screen is not listed that way
    #expect(!ClaudeRequestBuilder.userMessage(request: request).contains("in the list"))
    #expect(noted.components(separatedBy: "\n").filter { $0.hasPrefix("Note:") }.count == 1)   // the name starts no line
}
