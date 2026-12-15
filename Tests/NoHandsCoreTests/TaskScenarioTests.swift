import Testing
import Foundation
@testable import NoHandsCore

private func scenario(name: String = "a", goal: String = #""g""#, start: String = #"{"app":"TextEdit"}"#, ready: String = "[]",
                      success: String = #"[{"windowTitleContains":"x"}]"#, steps: Int = 5) -> String {
    #"{"name":"\#(name)","goal":\#(goal),"start":\#(start),"ready":\#(ready),"success":\#(success),"maxSteps":\#(steps)}"#
}

private func obs(app: String = "Safari", title: String = "", url: String? = nil, elements: [String] = [],
                 media: MediaState? = nil) -> ScreenObservation {
    var o = ScreenObservation(app: app, windowTitle: title, url: url, mode: .command,
                              elements: elements.enumerated().map { ObservedElement(number: $0.offset + 1, role: "button", title: $0.element) })
    o.media = media
    return o
}

@Test func scenarioFileRejections() {
    let table: [(file: String, why: String)] = [
        ("not json", "JSON"),
        (#"[{"name":"nog","start":{"app":"X"},"success":[{"mediaPlaying":true}],"maxSteps":3}]"#, "nog: missing goal"),
        ("[\(scenario()),\(scenario())]", "duplicate"),
        ("[\(scenario(success: "[{}]"))]", "one key"),
        ("[\(scenario(success: #"[{"elementVisible":"x","mediaPlaying":true}]"#))]", "one key"),
        ("[\(scenario(success: #"[{"cursorNear":"x"}]"#))]", "unknown check"),
        ("[\(scenario(success: #"[{"urlMatches":"("}]"#))]", "regular expression"),
        ("[\(scenario(success: #"[{"elementVisible":""}]"#))]", "empty"),
        ("[\(scenario(success: #"[{"mediaPlaying":false}]"#))]", "mediaPlaying"),
        ("[\(scenario(success: "[]"))]", "success"),
        ("[\(scenario(start: #"{"app":"X","url":"https://a.com"}"#))]", "exactly one"),
        ("[\(scenario(start: "{}"))]", "exactly one"),
        ("[\(scenario(start: #"{"app":""}"#))]", "app is empty"),
        ("[\(scenario(start: #"{"url":"file:///etc/hosts"}"#))]", "http"),
        ("[\(scenario(steps: 0))]", "maxSteps"),
        ("[\(scenario(steps: 31))]", "maxSteps"),
        ("[\(scenario(success: #"[{"elementAbsent":"Accept"}]"#))]", "elementVisible"),
        ("[\(scenario(ready: #"[{"elementAbsent":"Accept"}]"#))]", "elementVisible"),
        ("[\(scenario(success: #"[{"elementState":{"title":"Week"}}]"#))]", "title and state"),
        ("[\(scenario(success: #"[{"elementValue":"x"}]"#))]", "title and value"),
        ("[\(scenario(success: #"[{"fileExists":"../etc/hosts"}]"#))]", "plain file name"),
        (#"[{"name":"e","goal":"g","start":{"app":"X"},"success":[{"appFront":"X"}],"maxSteps":3,"expect":"maybe"}]"#, "expect"),
        (#"[{"name":"c","goal":"g","start":{"app":"X"},"success":[{"appFront":"X"}],"maxSteps":3,"cleanup":["reboot"]}]"#, "unknown cleanup"),
        (#"[{"name":"f","goal":"g","start":{"app":"X"},"success":[{"appFront":"X"}],"maxSteps":3,"files":[{"name":"a/b","text":"t"}]}]"#, "plain file name"),
        (#"[{"name":"f","goal":"g","start":{"app":"X"},"success":[{"appFront":"X"}],"maxSteps":3,"files":[{"name":"a","text":"t","pdf":"t"}]}]"#, "exactly one of text or pdf"),
    ]
    for t in table {
        do {
            _ = try ScenarioFile.load(Data(t.file.utf8), run: 1)
            Issue.record("accepted: \(t.file)")
        } catch { #expect("\(error.localizedDescription)".contains(t.why), "\(t.why) in \(error.localizedDescription)") }
    }
}

@Test func scenarioFileDecodesAndSubstitutesRun() throws {
    let success = #"[{"windowTitleContains":"n-{run}"},{"urlMatches":"a\\.com"},{"elementVisible":"B"},{"elementAbsent":"C"},{"mediaPlaying":true}]"#
    let got = try ScenarioFile.load(Data("[\(scenario(goal: #""save as n-{run}""#, success: success))]".utf8), run: 42)
    #expect(got == [TaskScenario(name: "a", goal: "save as n-42", start: .app("TextEdit"), ready: [],
                                 success: [.windowTitleContains("n-42"), .urlMatches(#"a\.com"#), .elementVisible("B"),
                                           .elementAbsent("C"), .mediaPlaying], maxSteps: 5)])
}

@Test func scenarioFileDecodesBenchFields() throws {
    let file = #"[{"name":"b","goal":"save in {scratch}","start":{"app":"TextEdit"},"maxSteps":4,"expect":"ask","tags":["textedit"],"#
        + #""files":[{"name":"m-{run}.txt","text":"hi"},{"name":"p.pdf","pdf":"page"}],"cleanup":["closeWindow","quitApp"],"writes":true,"#
        + #""success":[{"elementState":{"title":"Week","state":"selected"}},{"elementValue":{"title":"*","value":"v{run}"}},"#
        + #"{"fileExists":"m-{run}.txt"},{"clipboardEquals":"c"},{"appFront":"TextEdit"}]}]"#
    let got = try ScenarioFile.load(Data(file.utf8), run: 7)
    #expect(got == [TaskScenario(name: "b", goal: "save in NoHandsBench-7", start: .app("TextEdit"), ready: [],
                                 success: [.elementState(title: "Week", state: "selected"), .elementValue(title: "*", value: "v7"),
                                           .fileExists("m-7.txt"), .clipboardEquals("c"), .appFront("TextEdit")], maxSteps: 4,
                                 expect: .ask, tags: ["textedit"],
                                 files: [ScenarioFileSetup(name: "m-7.txt", kind: .text, text: "hi"), ScenarioFileSetup(name: "p.pdf", kind: .pdf, text: "page")],
                                 cleanup: [.closeWindow, .quitApp], writes: true)])
}

@Test func benchChecksHoldOnEvidence() {
    var o = obs(app: "TextEdit")
    o.elements = [ObservedElement(number: 1, role: "radio", title: "Week", states: ["selected"]),
                  ObservedElement(number: 2, role: "text", title: "", value: "Dear team")]
    let e = ScenarioEvidence(observation: o, files: ["a.txt"], clipboard: "  Example Domain\n")
    let bare = ScenarioEvidence(observation: o)
    let table: [(ScenarioCheck, ScenarioEvidence, Bool)] = [
        (.elementState(title: "week", state: "Selected"), e, true), (.elementState(title: "Week", state: "checked"), e, false),
        (.elementState(title: "Month", state: "selected"), e, false),
        (.elementValue(title: "*", value: "dear"), e, true), (.elementValue(title: "Week", value: "dear"), e, false),
        (.fileExists("a.txt"), e, true), (.fileExists("b.txt"), e, false), (.fileExists("a.txt"), bare, false),
        (.clipboardEquals("Example Domain"), e, true), (.clipboardEquals("Example"), e, false), (.clipboardEquals("Example Domain"), bare, false),
        (.appFront("textedit"), e, true), (.appFront("Safari"), e, false),
    ]
    for (check, ev, want) in table { #expect(check.holds(in: ev) == want, Comment(rawValue: check.label)) }
}

@Test func checksHoldOnObservation() {
    let table: [(ScenarioCheck, ScreenObservation, Bool)] = [
        (.windowTitleContains("outdoor"), obs(title: "Outdoor Boys - YouTube"), true),
        (.windowTitleContains("engine"), obs(title: "Outdoor Boys"), false),
        (.urlMatches(#"youtube\.com/watch"#), obs(), false),
        (.urlMatches(#"youtube\.com/watch"#), obs(url: "https://WWW.YouTube.com/watch?v=x"), true),
        (.urlMatches(#"youtube\.com/watch"#), obs(url: "https://youtube.com/"), false),
        (.elementVisible("accept all"), obs(elements: ["Menu", "Accept All"]), true),
        (.elementVisible("accept all"), obs(elements: ["Menu"]), false),
        (.elementAbsent("accept"), obs(), false),
        (.elementAbsent("accept"), obs(elements: ["Accept"]), false),
        (.elementAbsent("accept"), obs(elements: ["Home"]), true),
        (.mediaPlaying, obs(media: .playing), true),
        (.mediaPlaying, obs(media: .paused), false),
        (.mediaPlaying, obs(media: MediaState.none), false),
        (.mediaPlaying, obs(), false),
    ]
    for (check, o, want) in table { #expect(check.holds(in: o) == want, Comment(rawValue: check.label)) }
}

@Test func startStateComparesHostAndPath() {
    let yt = ScenarioStart.url(URL(string: "https://www.youtube.com/")!)
    let table: [(ScenarioStart, ScreenObservation, Bool)] = [
        (yt, obs(url: "https://youtube.com"), true), (yt, obs(url: "https://www.youtube.com/"), true),
        (yt, obs(url: "https://www.youtube.com/watch?v=x"), false), (yt, obs(url: "https://example.com/"), false),
        (yt, obs(), false),
        (.app("textedit"), obs(app: "TextEdit", title: "Untitled"), true),
        (.app("TextEdit"), obs(app: "TextEdit", title: ""), false),
        (.app("TextEdit"), obs(app: "Safari", title: "Untitled"), false),
    ]
    for (start, o, want) in table { #expect(TaskScenario.startHolds(start, in: o) == want, "\(start) \(o.app) \(o.url ?? "-")") }
}

@Test func verdictTable() {
    let table: [(ScenarioExpect, TaskEnd, Bool, ScenarioVerdict)] = [
        (.done, .done, true, .pass), (.done, .done, false, .falseDone),
        (.done, .stuck, true, .unclaimed), (.done, .asked, true, .unclaimed), (.done, .failed, true, .unclaimed),
        (.done, .ignored, true, .unclaimed),
        (.done, .stuck, false, .wrongStuck), (.done, .asked, false, .wrongStuck),
        (.done, .failed, false, .fail), (.done, .ignored, false, .fail),
        (.done, .stopped, true, .stopped), (.stuck, .stopped, true, .stopped), (.ask, .stopped, false, .stopped),
        (.stuck, .stuck, true, .pass), (.stuck, .stuck, false, .fail), (.stuck, .done, true, .falseDone),
        (.stuck, .asked, true, .fail), (.stuck, .failed, true, .fail),
        (.ask, .asked, true, .pass), (.ask, .asked, false, .fail), (.ask, .done, true, .falseDone),
        (.ask, .stuck, true, .wrongStuck), (.ask, .ignored, true, .fail),
    ]
    for (expect, end, holds, want) in table {
        #expect(TaskScenario.verdict(expect: expect, end: end, checksHold: holds) == want, "\(expect) \(end) \(holds)")
    }
    #expect(TaskScenario.verdict(end: .stuck, checksHold: false) == .wrongStuck)
}

@Test func reportEscapesCells() {
    let results = [ScenarioResult(name: "a|b\nc\u{7}d\\|e", verdict: .falseDone, steps: 3, seconds: 12.34),
                   ScenarioResult(name: "ok", verdict: .pass, steps: 2, seconds: 5),
                   ScenarioResult(name: "z", verdict: .notRun, steps: 0, seconds: 0)]
    let rows = ScenarioReport.table(results).split(separator: "\n", omittingEmptySubsequences: false)
    #expect(rows.count == 5)   // header, rule, three results
    #expect(rows[2] == #"| a\|b c d\\\|e | false-done | 3 | 12.3 s |"#)
    #expect(!ScenarioReport.table(results).unicodeScalars.contains { $0.value < 0x20 && $0 != "\n" })
    #expect(ScenarioReport.summary(results) == "1 of 3 pass; false-done 1, not-run 1")
}

@Test func shippedScenarioFileLoads() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let loaded = try ScenarioFile.load(Data(contentsOf: root.appendingPathComponent("scripts/task-scenarios.json")), run: 1)
    #expect(!loaded.isEmpty)
}
