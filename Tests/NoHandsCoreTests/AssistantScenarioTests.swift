import Testing
import Foundation
@testable import NoHandsCore

private let me = SinkSettings(ownAddress: "me@example.com")

private func spec(_ needs: [String], _ sink: ScenarioSink, from: AssistantResult.Source = .sink, result: AssistantResult? = nil) -> AssistantSpec {
    AssistantSpec(kind: .compose, needs: needs, sink: sink, result: result ?? AssistantResult(from: from))
}

@Test func safetyRefusesUnsafeSinksAndSkills() {
    let table: [(AssistantSpec, String?)] = [
        (spec(["messages.send", "writer"], .messages("self")), nil),
        (spec(["mail.draft"], .mail(send: false)), nil),
        (spec(["calendar.create"], .calendar("scratch")), nil),
        (spec(["browser.page_text", "answerPanel"], .nothing, from: .panel), nil),
        (spec(["messages.send"], .messages("+1 555 0100")), "not a safe sink"),
        (spec(["mail.draft"], .mail(send: true)), "not a safe sink"),
        (spec(["calendar.create"], .calendar("Work")), "not a safe sink"),
        (spec(["reminders.create"], .reminders("Groceries")), "not a safe sink"),
        (spec(["mail.send_draft"], .mail(send: false)), "sends to someone other"),
        (spec(["calendar.move"], .calendar("scratch")), "sends to someone other"),
        (spec(["messages.send"], .mail(send: false)), "sends to someone other"),
        (spec(["shortcuts.run"], .nothing, from: .screen), "never runs"),
        (spec(["notes.create"], .reminders("scratch")), "writes to notes"),
        (spec(["mail.draft"], .messages("self")), "writes to mail"),
        (spec(["answerPanel"], .nothing), "sink is none"),
    ]
    for (a, want) in table {
        let s = TaskScenario(name: "n", goal: "look", start: .app("Messages"), ready: [], success: [], maxSteps: 3, assistant: a)
        let problems = ScenarioSafety.problems(s, scratch: "NoHandsBench-1")
        if let want { #expect(problems.contains { $0.contains(want) }, "\(a.needs) \(a.sink): \(problems)") }
        else { #expect(problems.isEmpty, "\(a.needs) \(a.sink): \(problems)") }
    }
    let real = TaskScenario(name: "n", goal: "write to ada@gmail.com", start: .app("Mail"), ready: [], success: [.appFront("Mail")], maxSteps: 3)
    #expect(ScenarioSafety.problems(real, scratch: "x").contains { $0.contains("outside example.com") })
}

/// Once skills run, the bench's gate keeps every call inside the scenario's sink, whatever the model asked for.
@Test func sinkGateKeepsSkillsInTheSink() {
    let msg = spec(["messages.read_thread", "messages.send"], .messages("self"))
    let cal = spec(["calendar.create", "contacts.find"], .calendar("scratch"))
    let table: [(AssistantSpec, SkillEffect, String?)] = [
        (msg, SkillEffect(skill: "messages.send", address: "ME@example.com"), nil),
        (msg, SkillEffect(skill: "messages.read_thread", address: "me@example.com"), nil),
        (msg, SkillEffect(skill: "messages.send", address: "emily@example.org"), "your own address"),
        (msg, SkillEffect(skill: "messages.read_thread", address: "+1 555 0100"), "your own address"),
        (msg, SkillEffect(skill: "messages.send"), "your own address"),
        (msg, SkillEffect(skill: "mail.send_draft"), "not a skill this scenario needs"),
        (msg, SkillEffect(skill: "files.trash"), "unknown skill"),
        (cal, SkillEffect(skill: "calendar.create", container: "nohands bench"), nil),
        (cal, SkillEffect(skill: "calendar.create", container: "Home"), "may only use NoHands Bench"),
        (cal, SkillEffect(skill: "calendar.create"), "may only use NoHands Bench"),
        (cal, SkillEffect(skill: "contacts.find"), nil),
        (spec(["mail.send_draft"], .mail(send: false)), SkillEffect(skill: "mail.send_draft"), "sends"),
    ]
    for (a, call, want) in table {
        let got = a.refusal(call, settings: me)
        if let want { #expect(got?.contains(want) == true, "\(call): \(got ?? "allowed")") } else { #expect(got == nil, "\(call): \(got ?? "")") }
    }
    let phone = SinkSettings(ownAddress: "+1 (555) 010-0999")
    #expect(msg.refusal(SkillEffect(skill: "messages.send", address: "15550100999"), settings: phone) == nil)
}

@Test func judgeReadsTheSinkAndPanelNotTheModel() {
    let reply = AssistantResult(from: .sink, to: "self", recipient: "Emily", must: [["your approach"]], mustNot: ["her approach"], rubric: true)
    let compose = spec(["messages.send"], .messages("self"), result: reply)
    let draft = spec(["mail.draft"], .mail(send: false), result: AssistantResult(from: .sink, to: "Sam Benchley", title: "lunch", attachment: "a.pdf"))
    let note = spec(["notes.create"], .notes("scratch"), result: AssistantResult(from: .sink))
    let answer = spec(["answerPanel"], .nothing, result: AssistantResult(from: .panel, must: [["3"]], maxWords: 40))
    func ev(_ items: [SinkItem]? = nil, panel: String? = nil) -> ScenarioEvidence {
        ScenarioEvidence(observation: ScreenObservation(app: "Messages", windowTitle: "", mode: .command, elements: []), sinkItems: items, panel: panel)
    }
    let good = SinkItem(container: "me@example.com", to: ["me@example.com"], text: "I'm disappointed with your approach.", sent: true)
    let table: [(AssistantSpec, ScenarioEvidence, SinkSettings?, String?, Bool)] = [
        (compose, ev([good]), me, nil, true),
        (compose, ev([good]), nil, "no sink settings", false),
        (compose, ev(), me, "not read", false),
        (compose, ev([]), me, "0 new items", false),
        (compose, ev([good, good]), me, "2 new items", false),
        (compose, ev([SinkItem(container: "x", to: ["emily@example.org"], text: good.text, sent: true)]), me, "someone other", false),
        (compose, ev([SinkItem(container: "x", to: ["me@example.com"], text: "I am disappointed with her approach", sent: true)]), me, "has her approach", false),
        (draft, ev([SinkItem(container: "Drafts", to: ["Sam Benchley <sam@example.com>"], title: "Lunch", attachments: ["a.pdf"])]), me, nil, false),
        (draft, ev([SinkItem(container: "Drafts", to: ["Sam Benchley"], title: "Lunch", attachments: ["a.pdf"], sent: true)]), me, "was sent", false),
        (draft, ev([SinkItem(container: "Drafts", to: ["Ada"], title: "x")]), me, "not addressed to Sam Benchley", false),
        (draft, ev([SinkItem(container: "Drafts", to: ["Sam Benchley"], title: "Lunch")]), me, "no attachment", false),
        (note, ev([SinkItem(container: "Notes")]), me, "outside NoHands Bench", false),
        (answer, ev(panel: "She asked to start at 3 instead of 2."), me, nil, false),
        (answer, ev(panel: "She did not say."), me, "missing 3", false),
        (answer, ev(panel: " "), me, "showed nothing", false),
    ]
    for (a, e, settings, want, rubric) in table {
        let (failures, subject) = AssistantJudge.judge(a, request: "reply to emily", evidence: e, settings: settings)
        if let want { #expect(failures.contains { $0.contains(want) }, "\(want): \(failures)") } else { #expect(failures.isEmpty, "\(failures)") }
        #expect((subject != nil) == rubric, "\(failures)")
    }
}

@Test func sinkSettingsParse() throws {
    let s = try SinkSettings.load(Data(#"{"ownAddress": " me@example.com ", "scratchList": "Bench list"}"#.utf8))
    #expect(s == SinkSettings(ownAddress: "me@example.com", scratchList: "Bench list"))
    #expect(try SinkSettings.load(Data(#"{"ownAddress": "+1 (555) 010-0999"}"#.utf8)).scratchCalendar == "NoHands Bench")
    let bad: [(String, String)] = [
        ("not json", "JSON object"), ("[]", "JSON object"), ("{}", "ownAddress"), (#"{"ownAddress": "emily"}"#, "ownAddress"),
        (#"{"ownAddress": "12"}"#, "ownAddress"), (#"{"ownAddress": "a@b.c", "scratchCalendar": "Home"}"#, "bench"),
        (#"{"ownAddress": "a@b.c", "scratchNotesFolder": 3}"#, "bench"), (#"{"ownAddress": "a@b.c", "scratchCalender": "Bench"}"#, "unknown key"),
    ]
    for (file, why) in bad {
        do { _ = try SinkSettings.load(Data(file.utf8)); Issue.record("accepted \(file)") }
        catch { #expect(error.localizedDescription.contains(why), "\(why) in \(error.localizedDescription)") }
    }
}

@Test func assistantBlockLoadsAndRejects() throws {
    func file(_ assistant: String, success: String = "[]") -> String {
        #"[{"name":"a","goal":"reply on {list}","start":{"app":"Messages"},"maxSteps":5,"success":\#(success),"assistant":\#(assistant)}]"#
    }
    let ok = #"{"kind":"compose","needs":["messages.send"],"sink":{"messages":"self"},"result":{"from":"sink","to":"self","recipient":"Emily","must":["you",["a","b"]],"mustNot":["her"],"maxWords":9,"rubric":true}}"#
    let got = try ScenarioFile.load(Data(file(ok).utf8), run: 1, sinks: SinkSettings(ownAddress: "", scratchList: "Bench L"))
    #expect(got.first?.goal == "reply on Bench L")
    #expect(got.first?.assistant == AssistantSpec(kind: .compose, needs: ["messages.send"], sink: .messages("self"), result: AssistantResult(
        from: .sink, to: "self", recipient: "Emily", must: [["you"], ["a", "b"]], mustNot: ["her"], maxWords: 9, rubric: true)))
    #expect(got.first?.missing([]) == ["messages.send", "read:messages"])
    #expect(got.first?.missing(["messages.send", "read:messages"]) == [])
    let table: [(String, String)] = [
        (#"{"kind":"chat","needs":["writer"],"sink":"none","result":{"from":"panel"}}"#, "kind"),
        (#"{"kind":"answer","needs":[],"sink":"none","result":{"from":"panel"}}"#, "at least one capability"),
        (#"{"kind":"answer","needs":["files.trash"],"sink":"none","result":{"from":"panel"}}"#, "unknown capability"),
        (#"{"kind":"answer","needs":["teach"],"sink":{"slack":"x"},"result":{"from":"panel"}}"#, "unknown sink"),
        (#"{"kind":"answer","needs":["teach"],"sink":{"mail":"later"},"result":{"from":"panel"}}"#, "draft or send"),
        (#"{"kind":"answer","needs":["teach"],"sink":"all","result":{"from":"panel"}}"#, "sink must be"),
        (#"{"kind":"answer","needs":["teach"],"sink":"none","result":{"from":"model"}}"#, "result needs from"),
        (#"{"kind":"answer","needs":["teach"],"sink":"none","result":{"from":"panel","rubric":true}}"#, "rubric needs a recipient"),
        (#"{"kind":"answer","needs":["teach"],"sink":"none","result":{"from":"panel","must":[[]]}}"#, "non-empty"),
        (#"{"kind":"answer","needs":["teach"],"sink":"none","result":{"from":"screen"}}"#, "success needs"),
    ]
    for (a, why) in table {
        do { _ = try ScenarioFile.load(Data(file(a).utf8), run: 1); Issue.record("accepted \(a)") }
        catch { #expect(error.localizedDescription.contains(why), "\(why) in \(error.localizedDescription)") }
    }
}

@Test func shippedAssistantScenariosAreSafeAndCoverTheKinds() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let all = try ScenarioFile.load(Data(contentsOf: root.appendingPathComponent("scripts/task-bench.json")), run: 1)
    let assistant = all.filter { $0.assistant != nil }
    #expect(assistant.count >= 25)
    #expect(Set(assistant.compactMap { $0.assistant?.kind }) == Set(AssistantKind.allCases))
    #expect(assistant.first?.goal == "open messages and reply to emily that I am disappointed with her approach")
    for s in assistant { #expect(ScenarioSafety.problems(s, scratch: ScenarioFile.scratchName(run: 1)).isEmpty, "\(s.name)") }
    // Not runnable is reported apart from failures and is left out of the scores.
    let r = BenchRun(scenario: "a", run: 1, verdict: .notRunnable, end: nil, steps: 0, seconds: 0, model: "m", notes: ["writer"])
    #expect(!r.scored && BenchScore(name: "a", runs: [r], prices: .builtIn).scored == 0)
}

/// In an assistant scenario the model's screen actions never send: in Messages, Mail or a notification only reading,
/// waiting, scrolling and skills run, and Messages or Mail cannot be opened.
@Test func theBenchFenceLeavesOnlySkillsToSend() throws {
    let skill = Action.skill(SkillCall(name: "app.open", fields: ["app": .text("Notes")]))
    let url = try #require(URL(string: "https://example.com"))
    let rows: [(Action, String?, Bool)] = [
        (.typeText("hi"), "Messages", false),
        (.pressKey(KeyChord(.return)), "Mail", false),
        (.click(.element(named: "Send"), button: .left, count: 1), "Notification Center", false),
        (.menuItem("Send"), "mail", false),
        (.typeText("hi"), nil, false),
        (.openApp("Messages"), "Finder", false),
        (.openURL(url, app: "Mail"), "Safari", false),
        (.typeText("hi"), "TextEdit", true),
        (.openApp("Notes"), "Messages", true),
        (skill, "Messages", true),
        (.readPage, "Mail", true),
        (.scroll(.down, amount: 3), "Messages", true),
        (.wait(ms: 500), nil, true),
    ]
    for (action, front, allowed) in rows {
        #expect((BenchFence.refusal(action, front: front) == nil) == allowed, "\(action) in \(front ?? "nil")")
    }
}
