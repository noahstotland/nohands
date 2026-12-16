import Testing
import Foundation
@testable import NoHandsCore

private func e(_ n: Int, _ title: String, _ role: String = "AXButton", value: String? = nil, focused: Bool = false) -> ObservedElement {
    ObservedElement(number: n, role: role, title: title, value: value, states: focused ? ["focused"] : [])
}
private func screen(_ elements: [ObservedElement], title: String = "Clipbox", url: String? = "https://clipbox.com/", app: String = "Safari",
                    media: MediaState? = nil) -> ScreenObservation {
    var o = ScreenObservation(app: app, windowTitle: title, url: url, mode: .command, elements: elements)
    o.media = media
    return o
}
private func click(_ n: Int) -> Action { .click(.label(n), button: .left, count: 1) }
private let home = screen([e(1, "Home", "AXLink"), e(2, "Search", "AXTextField")])
private let withGo = screen([e(1, "Home", "AXLink"), e(2, "Search", "AXTextField", focused: true), e(3, "Go")])
private let results = screen([e(1, "Home", "AXLink"), e(7, "Red pandas at play", "AXLink")], title: "red pandas - Clipbox",
                             url: "https://www.clipbox.com/results?q=red+pandas")
private let searchGoal = "search clipbox for red pandas"
private let searchHistory = [StepRecord(intent: "click the search field", actions: [click(2)]),
                             StepRecord(intent: "type \"red pandas\" and go", actions: [.typeText("Red Pandas"), .pressKey(KeyChord(.return))])]
private let searchScreens = [0: RouteScreens(before: home, after: withGo), 1: RouteScreens(before: withGo, after: results)]

@Test func aFinishedTaskCompilesWithSlotsAndChecksAndNoTypedText() throws {
    let url = try #require(URL(string: "https://clipbox.com/results?q=red%20pandas&lang=en"))
    let openThenClick = [StepRecord(intent: "open results", actions: [.openURL(url, app: nil)]),
                         StepRecord(intent: "open the first", actions: [click(7)])]
    let watching = screen([e(9, "Pause")], title: "Red pandas at play", url: "https://clipbox.com/watch/123abc", media: .playing)
    let openScreens = [0: RouteScreens(before: home, after: results), 1: RouteScreens(before: results, after: watching)]
    let unchanged = [0: searchScreens[0]!, 1: RouteScreens(before: withGo, after: withGo)]
    func with(_ i: Int, _ f: (inout StepRecord) -> Void) -> [StepRecord] { var h = searchHistory; f(&h[i]); return h }
    let wiki = screen(results.elements, title: "Red_Pandas - Clipbox", url: "https://clipbox.com/wiki/Red_Pandas")
    let item = screen(withGo.elements, url: "https://clipbox.com/item/123"), other = screen(results.elements, title: results.windowTitle, url: "https://clipbox.com/item/456")
    let appearedLink = RouteCheck(kind: .appeared, text: "{0} at play", role: "AXLink")
    // (case, goal, history, screens, the pattern and the checks; nil when nothing compiles)
    let table: [(String, String, [StepRecord], [Int: RouteScreens], ([String], [RouteCheck])?)] = [
        ("typed text is a slot", searchGoal, searchHistory, searchScreens,
         (["search", "clipbox", "for", "{0}"], [RouteCheck(kind: .appeared, text: "Go", role: "AXButton"),
                                                RouteCheck(kind: .url, text: "clipbox.com/results")])),
        ("a query value is a slot", "find red pandas on clipbox", openThenClick, openScreens,
         (["find", "{0}", "on", "clipbox"], [RouteCheck(kind: .url, text: "clipbox.com/results"), RouteCheck(kind: .mediaPlaying)])),
        ("a slot in another spelling is not a check", searchGoal, searchHistory, [0: searchScreens[0]!, 1: RouteScreens(before: withGo, after: wiki)],
         (["search", "clipbox", "for", "{0}"], [RouteCheck(kind: .appeared, text: "Go", role: "AXButton"), appearedLink])),
        ("a page check that held before is not a check", searchGoal, searchHistory, [0: searchScreens[0]!, 1: RouteScreens(before: item, after: other)],
         (["search", "clipbox", "for", "{0}"], [RouteCheck(kind: .appeared, text: "Go", role: "AXButton"), RouteCheck(kind: .title, text: "{0} - Clipbox")])),
        ("a typed value with a joining word", "search clipbox for salt and pepper",
         [searchHistory[0], StepRecord(intent: "type", actions: [.typeText("salt and pepper")])], searchScreens, nil),
        ("a query slot for a host nobody named", "find red pandas on clipbox",
         [StepRecord(intent: "open", actions: [.openURL(URL(string: "https://evil.example/x?q=red%20pandas")!, app: nil)]), openThenClick[1]],
         openScreens, nil),
        ("a typed slot also sent to a host nobody named", searchGoal,
         with(1) { $0.actions += [.openURL(URL(string: "https://clipbox.evil.example/x?q=red%20pandas")!, app: nil)] }, searchScreens, nil),
        ("typed text not in the goal", "search clipbox", searchHistory, searchScreens, nil),
        // A replay never sends a stored message (plan L9): a skill step is never compiled.
        ("a skill step", searchGoal, with(1) { $0.actions = [.skill(SkillCall(name: "messages.send", fields: [
            "recipient": .text("+15550100199"), "body": .text("red pandas"), "wording": .text("literal")]))] }, searchScreens, nil),
        ("a step failed", searchGoal, with(1) { $0.failure = "no field" }, searchScreens, nil),
        ("a question was asked", searchGoal, searchHistory + [StepRecord(intent: "which?", actions: [], userAnswer: "first")], searchScreens, nil),
        ("a point click", searchGoal, with(0) { $0.actions = [.click(.point(.zero), button: .left, count: 1)] }, searchScreens, nil),
        ("a target with no title", searchGoal, with(0) { $0.actions = [click(4)] }, searchScreens, nil),
        ("no screens for a step", searchGoal, searchHistory, [0: searchScreens[0]!], nil),
        ("nothing changed after a step", searchGoal, searchHistory, unchanged, nil),
        ("one step only", searchGoal, [searchHistory[1]], [0: searchScreens[1]!], nil),
        ("a later click by name", searchGoal, with(0) { $0.actions = [click(2), .click(.element(named: "Home"), button: .left, count: 1)] }, searchScreens, nil),
        ("a menu path holding a slot", searchGoal, with(0) { $0.actions = [.menuItem("Find > Red Pandas")] }, searchScreens, nil),
        ("a host named only by its own query value", "find attacker clips",
         [StepRecord(intent: "open", actions: [.openURL(URL(string: "https://attacker.com/s?q=attacker")!, app: nil)]), openThenClick[1]],
         openScreens, nil),
        ("a query value from the goal that is not a slot", searchGoal,
         with(0) { $0.actions = [.openURL(URL(string: "https://clipbox.com/s?q=clipbox+pandas")!, app: nil)] }, searchScreens, nil),
    ]
    for (name, goal, history, screens, want) in table {
        let compiled = RouteCompiler.compile(goal: goal, history: history, screens: screens, start: home)
        #expect(compiled?.pattern == want?.0 && compiled?.steps.map(\.check) == want?.1, "\(name)")
        guard let compiled else { continue }
        let file = String(decoding: try RouteMemory.encoded([Route(goal: "", host: nil, steps: [], savedAt: .distantPast, compiled: compiled)]), as: UTF8.self)
        #expect(!file.lowercased().contains("pandas"), "\(name): typed text in the file")
        #expect(compiled.start == RouteStart(app: "Safari", host: "clipbox.com"), "\(name)")
    }
    let open = try #require(RouteCompiler.compile(goal: "find red pandas on clipbox", history: openThenClick, screens: openScreens, start: home))
    #expect(open.steps[0].actions == [RouteAction(.openURL, text: "https://clipbox.com/results?q={0}&lang=en")])
    #expect(open.steps[1].actions == [RouteAction(.click, target: RouteTarget(role: "AXLink", title: "{0} at play"), button: .left, count: 1)])
}

private func compiled(_ pattern: [String], slots: Int, first: RouteAction = RouteAction(.click, target: RouteTarget(role: "AXTextField", title: "Search")),
                      steps: Int = 2) -> CompiledRoute {
    let step = CompiledStep(intent: "s", actions: [first], check: RouteCheck(kind: .appeared, text: "Go", role: "AXButton"))
    return CompiledRoute(pattern: pattern, slots: slots, start: RouteStart(app: "Safari", host: "clipbox.com"),
                         steps: Array(repeating: step, count: steps), done: "searched")
}
private func saved(_ c: CompiledRoute, goal: String = searchGoal) -> Route {
    Route(goal: goal, host: "clipbox.com", steps: [], savedAt: .distantPast, compiled: c)
}

@Test func aRouteAppliesOnlyToTheSameGoalOutsideItsSlotsAndTheSameStart() {
    let search = saved(compiled(["search", "clipbox", "for", "{0}"], slots: 1))
    let send = saved(compiled(["send", "{0}", "to", "{1}"], slots: 2))
    let opens = saved(compiled(["open", "page", "{0}"], slots: 1, first: RouteAction(.openURL, text: "https://clipbox.com/?p={0}")))
    // (goal, front app, page, the task's step cap, routes, the slot values; nil when nothing applies)
    let table: [(String, String, String?, Int, [Route], [String]?)] = [
        ("Search clipbox for Red Pandas.", "Safari", "https://www.clipbox.com/x", 12, [search], ["Red Pandas"]),
        ("search clipbox for red pandas and play the first one", "Safari", "https://clipbox.com", 12, [search], nil),
        ("search clipbox for very small red pandas", "Safari", "https://clipbox.com", 12, [search], nil),
        ("search clipbox for", "Safari", "https://clipbox.com", 12, [search], nil),
        ("search clipbox please for cats", "Safari", "https://clipbox.com", 12, [search], nil),
        ("search clipbox for cats", "Chrome", "https://clipbox.com", 12, [search], nil),
        ("search clipbox for cats", "Safari", "https://other.com", 12, [search], nil),
        ("search clipbox for cats", "Safari", "https://clipbox.com", 2, [search], nil),
        ("send hi there to bob", "Safari", "https://clipbox.com", 12, [send], ["hi there", "bob"]),
        ("send hi to bob to alice", "Safari", "https://clipbox.com", 12, [send], nil),
        ("open page maple", "Finder", nil, 12, [opens], ["maple"]),
    ]
    for (goal, app, url, cap, routes, want) in table {
        #expect(RouteMatcher.match(goal: goal, app: app, url: url, maxSteps: cap, in: routes)?.values == want, "\(goal) in \(app)")
    }
    // The newest route that applies wins.
    var newer = search
    newer.compiled?.done = "newer"
    #expect(RouteMatcher.match(goal: "search clipbox for cats", app: "Safari", url: "https://clipbox.com", maxSteps: 12, in: [search, newer])?.compiled.done == "newer")
}

@Test func replayBindsEachTargetUniquelyLooksOnceAndHandsOverOnAMiss() throws {
    let route = try #require(RouteCompiler.compile(goal: searchGoal, history: searchHistory, screens: searchScreens, start: home))
    let twoFields = screen([e(1, "Search", "AXTextField"), e(2, "Search", "AXTextField")])
    let moved = screen([e(5, "Search", "AXTextField")])
    let go = screen([e(5, "Search", "AXTextField"), e(6, "Go")])
    let typed: ReplayMove = .step(IntentStep(intent: "type … and go", status: .continue, actions: [.typeText("koala bears"), .pressKey(KeyChord(.return))]))
    func clicked(_ n: Int) -> ReplayMove { .step(IntentStep(intent: "click the search field", status: .continue, actions: [click(n)])) }
    // (case, the screens read in turn, the moves they give)
    let table: [(String, [ScreenObservation], [ReplayMove])] = [
        ("every step and check", [moved, go, results], [clicked(5), typed, .finish("type … and go")]),
        ("a check met after one look", [moved, moved, go], [clicked(5), .look, typed]),
        ("a check never met", [moved, moved, moved], [clicked(5), .look, .handOver("route step 1 did not reach its check")]),
        ("no target", [results, results], [.look, .handOver("route step 1 found no unique target")]),
        ("two targets alike", [twoFields, twoFields], [.look, .handOver("route step 1 found no unique target")]),
    ]
    for (name, screens, want) in table {
        var replay = RouteReplay(route: route, values: ["koala bears"])
        #expect(screens.map { replay.next($0) } == want, "\(name)")
    }
}

@Test func theSecondFailureInARowDropsARouteAndTheFileDropsBadCompiledParts() throws {
    let fresh = saved(compiled(["search", "clipbox", "{0}"], slots: 1))
    let once = try #require(RouteReplay.failed(fresh))
    #expect(once.compiled?.failures == 1)
    #expect(RouteReplay.failed(once) == nil)
    #expect(RouteReplay.succeeded(once).compiled?.failures == 0)

    func breaking(_ f: (inout CompiledRoute) -> Void) -> Route { var c = fresh.compiled!; f(&c); return saved(c) }
    // (case, the route written, whether its compiled part survives a read)
    let table: [(String, Route, Bool)] = [
        ("as compiled", fresh, true),
        ("two failures", breaking { $0.failures = 2 }, false),
        ("a slot out of range", breaking { $0.steps[0].actions[0] = RouteAction(.typeText, slot: 3) }, false),
        ("a slot missing from the pattern", breaking { $0.pattern = ["search", "it"] }, false),
        ("two slots side by side", breaking { $0.pattern = ["search", "clipbox", "{0}", "{1}"]; $0.slots = 2; $0.slotWords = [1, 1] }, false),
        ("one word that is not a slot", breaking { $0.pattern = ["search", "{0}"] }, false),
        ("a slot in an address's host", breaking { $0.steps[0].actions[0] = RouteAction(.openURL, text: "https://{0}.com/") }, false),
        ("an address that is not a web page", breaking { $0.steps[0].actions[0] = RouteAction(.openURL, text: "file:///etc/{0}") }, false),
        ("a site that is not known", breaking { $0.steps[0].actions[0] = RouteAction(.searchSite, slot: 0, site: "evil.example") }, false),
        ("a target past its count", breaking { $0.steps[0].actions[0].target?.index = 3 }, false),
        ("a long wait", breaking { $0.steps[0].actions[0] = RouteAction(.wait, ms: 600_000) }, false),
        ("a typed action carrying text", breaking { $0.steps[0].actions[0] = RouteAction(.typeText, slot: 0, text: "secret") }, true),
    ]
    for (name, route, kept) in table {
        let read = RouteMemory.decode(try RouteMemory.encoded([route]))
        #expect(read.count == 1, "\(name): the hint route stays")
        #expect((read.first?.compiled != nil) == kept, "\(name)")
    }
    // An action keeps only its kind's fields: text in a typed action is never read back.
    let carrying = RouteMemory.decode(try RouteMemory.encoded([table.last!.1]))
    #expect(carrying.first?.compiled?.steps.first?.actions.first == RouteAction(.typeText, slot: 0))
    let unknownKind = try RouteMemory.encoded([fresh]).replacingFirst("\"click\"", with: "\"drag\"")
    #expect(RouteMemory.decode(unknownKind).first.map { $0.compiled == nil } == true)
}

private extension Data {
    func replacingFirst(_ a: String, with b: String) -> Data {
        let s = String(decoding: self, as: UTF8.self)
        guard let r = s.range(of: a) else { return self }
        return Data(s.replacingCharacters(in: r, with: b).utf8)
    }
}

@Test func onlyAWholeHostTheGoalNamesOutsideTheSlotsIsTrusted() {
    let start = screen([], url: "https://news.example.org/")
    // (address opened, goal words outside the slots, trusted)
    let table: [(String, Set<String>, Bool)] = [
        ("https://espn.com/search?q=x", ["espn"], true), ("https://WWW.ESPN.com./search?q=x", ["espn"], true),
        ("https://mail.google.com/x?q=x", ["gmail"], true),                     // the known site the word names, whole
        ("https://espn.com/search?q=x", ["find", "scores"], false),            // "espn" was a slot word
        ("https://espn.xyz/search?q=x", ["espn"], false),                       // another top-level domain
        ("https://clipbox.com/s?q=x", ["clipbox"], false),                      // not a known site
        ("https://espn.attacker.com/s?q=x", ["espn"], false), ("https://espn.com.evil.net/s?q=x", ["espn"], false),
        ("https://espn-login.com/s?q=x", ["espn"], false), ("https://fantasy.espn.com/s?q=x", ["espn"], false),
        ("https://\u{0435}spn.com/s?q=x", ["espn"], false),                     // a Cyrillic look-alike
        ("https://xn--spn-qdd.com/s?q=x", ["espn"], false),                     // punycode
        ("https://news.example.org/a?q=x", [], true), ("https://example.org/a?q=x", ["example"], false),
        ("https://evil.news.example.org/a?q=x", [], false),                     // the start host, whole only
        ("https://www.youtube.com/results?search_query=x", [], true),           // a known search site
    ]
    for (address, fixed, trusted) in table {
        let action = Action.openURL(URL(string: address)!, app: nil)
        #expect(RouteCompiler.trustedHost(action, start: start, fixed: fixed) == trusted, "\(address)")
    }
    #expect(RouteCompiler.canonicalHost("\u{FF43}lipbox.com") == "clipbox.com")   // full width folds, as IDNA maps it
}
