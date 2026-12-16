import Testing
import Foundation
@testable import NoHandsCore

private func fixture() throws -> ShortTaskFixture {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../scripts/short-task-eval.json")
    guard case .shortTask(let f) = try EvalFile.decode(try Data(contentsOf: url)) else { throw CocoaError(.fileReadCorruptFile) }
    return f
}

private func menu(_ path: String, enabled: Bool = true, submenu: Bool = false) -> MenuEntry {
    let parts = path.components(separatedBy: " > ")
    return MenuEntry(title: parts.last!, path: Array(parts.dropLast()), enabled: enabled, hasSubmenu: submenu)
}

/// The model can only pick what the code offers: in every fixture, each accepted choice is among the at most 15
/// candidates the ranking gives at its step (the first step from the whole menu tree and window).
@Test func theRankingOffersEveryAcceptedChoice() throws {
    let f = try fixture()
    #expect(f.cases.count >= 60)
    for c in f.cases where !c.expectsNotSupported {
        for k in c.steps.indices {
            let offered = c.candidates(step: k, menus: f.apps[c.app]!)
            #expect(offered.count <= ShortTaskCandidates.limit)
            let accept = c.steps[k].accept.filter { $0 != "done" }
            #expect(accept.isEmpty || offered.contains { o in accept.contains { RouterEval.normalize($0) == RouterEval.normalize(o.name) } },
                    "\(c.app): \(c.say) step \(k + 1)")
        }
    }
}

@Test func theRankingLeavesOutWhatCannotBeChosen() {
    let menus = [
        menu("File > Export as PDF…", enabled: false), menu("File > Export To", submenu: true), menu("Apple > Restart…"),
        menu("File > Ехport PDF"),   // Cyrillic Е: a title in disguise
        menu("File > Export as Image…"),
    ]
    let elements = [
        ObservedElement(number: 1, role: "button", title: "Export", states: ["disabled"]),
        ObservedElement(number: 2, role: "statictext", title: "Export settings"),
        ObservedElement(number: 3, role: "button", title: ""),
        ObservedElement(number: 4, role: "button", title: "Export PDF"),
    ]
    let names = ShortTaskCandidates.rank(request: "uh export it as a pdf", menus: menus, elements: elements).map(\.name)
    #expect(names == ["Export PDF", "File > Export as Image…"])
    #expect(ShortTaskCandidates.rank(request: "turn on bluetooth", menus: menus, elements: elements).isEmpty)
}

@Test func anAnswerMustNameWhatWasOffered() {
    let table: [(String, Int, Int, ShortTaskAnswer?)] = [
        (#"{"answer":"pick","number":2,"value":""}"#, 3, 0, .pick(2, value: nil)),
        (#"{"answer":"pick","number":1,"value":"600"}"#, 3, 0, .pick(1, value: "600")),
        (#"{"answer":"pick","number":4,"value":""}"#, 3, 0, nil),
        (#"{"answer":"pick","number":0,"value":""}"#, 3, 0, nil),
        (#"{"answer":"none","reason":"no PNG"}"#, 3, 0, .none(reason: "no PNG")),
        (#"{"answer":"done"}"#, 3, 0, nil),
        (#"{"answer":"done"}"#, 3, 1, .done),
        (#"{"answer":"click","number":1}"#, 3, 0, nil),
    ]
    for (payload, count, done, want) in table {
        #expect((try? ShortTaskAnswer.decode(payload, count: count, stepsDone: done)) == want, "\(payload)")
    }
}

/// A choice becomes an existing action, and the guards judge it exactly as they judge the same action from a task
/// step: a destructive menu item waits for a yes, a close the request did not ask for is refused.
@Test func aChoiceRunsAsAnActionTheGuardsHold() {
    let deleteNote = ShortTaskCandidate(title: "Delete Note", kind: .menu(path: ["Edit"]))
    let action = deleteNote.action(value: nil)
    #expect(action == .menuItem("Edit > Delete Note", exact: true))
    #expect(IrreversibleGuard.held([action], labels: [:], goal: "pin this note") == "delete")
    #expect(IrreversibleGuard.held([action], labels: [:], goal: "pin this note")
            == IrreversibleGuard.held([.menuItem("Edit > Delete Note", exact: true)], labels: [:], goal: "pin this note"))
    let close = ShortTaskCandidate(title: "Close Window", kind: .menu(path: ["File"])).action(value: nil)
    #expect(ShortcutGuard.blocked([close], goal: "show the sidebar") != nil)

    func el(_ role: String, _ value: String? = nil) -> ShortTaskCandidate { ShortTaskCandidate(title: "X", kind: .element(role: role, label: 4, value: value)) }
    let table: [(ShortTaskCandidate, String?, Action)] = [
        (el("button"), "anything", .click(.label(4), button: .left, count: 1)),
        (el("textfield"), "600", .setValue(.label(4), "600")),
        (el("searchfield"), nil, .focusElement(.label(4))),
        (el("checkbox", "0"), "on", .setChecked(.label(4), true)),
        (el("checkbox", "1"), "Off", .setChecked(.label(4), false)),
        (el("checkbox"), nil, .setChecked(.label(4), nil)),
        (el("popupbutton"), "PNG", .click(.label(4), button: .left, count: 1)),
    ]
    for (candidate, value, want) in table { #expect(candidate.action(value: value) == want, "\(candidate.kind) \(value ?? "nil")") }
}

private func screen(_ elements: [ObservedElement], surface: String? = nil, title: String = "Report") -> ScreenObservation {
    var o = ScreenObservation(app: "Pages", windowTitle: title, mode: .command, elements: elements)
    o.surface = surface
    return o
}

@Test func aStepIsCheckedOnTheScreen() {
    let field = ShortTaskCandidate(title: "Width", kind: .element(role: "textfield", label: 1, value: "1200"))
    let box = ShortTaskCandidate(title: "Snap", kind: .element(role: "checkbox", label: 1, value: "0"))
    let button = ShortTaskCandidate(title: "Next…", kind: .element(role: "button", label: 1, value: nil))
    let item = ShortTaskCandidate(title: "PDF…", kind: .menu(path: ["File", "Export To"]))
    func w(_ v: String) -> [ObservedElement] { [ObservedElement(number: 1, role: "textfield", title: "Width", value: v)] }
    func b(_ v: String) -> [ObservedElement] { [ObservedElement(number: 1, role: "checkbox", title: "Snap", value: v)] }
    let next = [ObservedElement(number: 1, role: "button", title: "Next…")]
    let table: [(ShortTaskCandidate, Action, String?, ScreenObservation, ScreenObservation, ShortTaskCheck.Verdict)] = [
        (item, item.action(value: nil), nil, screen([]), screen([]), .worked(opened: nil)),
        (item, item.action(value: nil), nil, screen([]), screen(next, surface: "Export Your Document"), .worked(opened: "Export Your Document")),
        (item, item.action(value: nil), "menu item PDF… is disabled", screen([]), screen([]), .failed("menu item PDF… is disabled")),
        (field, .setValue(.label(1), "600"), nil, screen(w("1200")), screen(w("600")), .worked(opened: nil)),
        (field, .setValue(.label(1), "600"), nil, screen(w("1200")), screen(w("1200")), .failed("\"Width\" did not take \"600\"")),
        (box, .setChecked(.label(1), true), nil, screen(b("0")), screen(b("1")), .worked(opened: nil)),
        (box, .setChecked(.label(1), true), nil, screen(b("0")), screen(b("0")), .failed("\"Snap\" did not change")),
        (box, .setChecked(.label(1), nil), nil, screen(b("1")), screen(b("0")), .worked(opened: nil)),
        (button, .click(.label(1), button: .left, count: 1), nil, screen(next, surface: "Export"), screen([], title: "Save"), .worked(opened: "window Save")),
        (button, .click(.label(1), button: .left, count: 1), nil, screen(next), screen(next), .failed("pressing \"Next…\" changed nothing")),
    ]
    for (chosen, action, failure, before, after, want) in table {
        #expect(ShortTaskCheck.verdict(chosen, action: action, failure: failure, before: before, after: after) == want, "\(chosen.name) \(action)")
    }
}

/// A fake app: menus, and what each pressed name turns the screen into.
@MainActor private final class FakeApp {
    var answers: [String]
    var prompts: [ModelPrompt] = []
    var acted: [Action] = []
    var after: [String: ShortTaskView]
    var failure: String?
    var stopAfterAct = false
    var stopped = false
    init(answers: [String], after: [String: ShortTaskView] = [:]) { self.answers = answers; self.after = after }

    func run(_ request: String, _ first: ShortTaskView) async throws -> ShortTaskEnd {
        try await ShortTaskLoop.run(request: request, first: first, choose: { prompt in
            prompts.append(prompt)
            return answers.isEmpty ? #"{"answer":"none","reason":""}"# : answers.removeFirst()
        }, act: { action, chosen in
            acted.append(action)
            if stopAfterAct { stopped = true; return .ended(.stopped(nil)) }
            return .ran(failure: failure, after: after[chosen.name] ?? first)
        }, stopped: { stopped })
    }
}

@MainActor @Test func theLoopChoosesActsAndChecksUpToThreeSteps() async throws {
    let first = ShortTaskView(screen: screen([]), menus: [menu("File > Export To > PDF…"), menu("File > Export as Image…"), menu("Edit > Delete")])
    let sheet = ShortTaskView(screen: screen([ObservedElement(number: 1, role: "button", title: "Cancel"),
                                              ObservedElement(number: 2, role: "button", title: "Next…")], surface: "Export Your Document"))
    let save = ShortTaskView(screen: screen([ObservedElement(number: 1, role: "button", title: "Export")], surface: "Save"))
    let saved = ShortTaskView(screen: screen([]))
    let replace = ShortTaskView(screen: screen([ObservedElement(number: 1, role: "button", title: "Replace")], surface: "Replace"))
    let pick1 = #"{"answer":"pick","number":1,"value":""}"#, pick2 = #"{"answer":"pick","number":2,"value":""}"#
    let none = #"{"answer":"none","reason":"no such export"}"#
    // (request, answers, screens after each name, failure, stop at act; want end, model calls, actions run)
    let table: [(String, [String], [String: ShortTaskView], String?, Bool, ShortTaskEnd, Int, Int)] = [
        ("export it as a powerpoint", [none], [:], nil, false, .notSupported(reason: "no such export"), 1, 0),
        ("turn on bluetooth", [], [:], nil, false, .notSupported(reason: "nothing in Pages matches"), 0, 0),
        ("export as pdf", [pick1], [:], nil, false, .done("File > Export To > PDF…"), 1, 1),
        ("export as pdf", [pick1, pick2, pick1], ["File > Export To > PDF…": sheet, "Next…": save, "Export": saved], nil, false,
         .done("File > Export To > PDF… (Export Your Document opened), then Next… (Save opened), then Export"), 3, 3),
        ("export as pdf", [pick1, none], ["File > Export To > PDF…": sheet], nil, false,
         .failed("did File > Export To > PDF… (Export Your Document opened); nothing there finishes it"), 2, 1),
        ("export as pdf", [pick1], [:], "menu item PDF… is disabled", false, .failed("menu item PDF… is disabled"), 1, 1),
        ("export as pdf", [pick1], [:], nil, true, .stopped(nil), 1, 1),
        ("export as pdf", [pick1, pick2], ["File > Export To > PDF…": sheet, "Next…": sheet], nil, false,
         .failed("pressing \"Next…\" changed nothing"), 2, 2),
        // Still a dialog after three steps: no fourth.
        ("export as pdf", [pick1, pick2, pick1, pick1], ["File > Export To > PDF…": sheet, "Next…": save, "Export": replace], nil, false,
         .done("File > Export To > PDF… (Export Your Document opened), then Next… (Save opened), then Export (Replace opened)"), 3, 3),
    ]
    for (request, answers, after, failure, stop, want, calls, acts) in table {
        let app = FakeApp(answers: answers, after: after)
        app.failure = failure
        app.stopAfterAct = stop
        #expect(try await app.run(request, first) == want, "\(request) \(answers.count)")
        #expect(app.prompts.count == calls && app.acted.count == acts, "\(request) \(answers.count)")
    }
    // The second call chooses inside the sheet, knowing what was done, and may say done.
    let app = FakeApp(answers: [pick1, #"{"answer":"done"}"#], after: ["File > Export To > PDF…": sheet])
    #expect(try await app.run("export as pdf", first) == .done("File > Export To > PDF… (Export Your Document opened)"))
    #expect(app.prompts[1].user.contains("Done so far: 1. File > Export To > PDF… (Export Your Document opened)"))
    #expect(app.prompts[1].user.contains("2. button \"Next…\"") && !app.prompts[1].user.contains("menu:"))
    // An answer off the schema is an error, never a guess.
    await #expect(throws: ModelAnswerError.self) { try await FakeApp(answers: [#"{"answer":"pick","number":9,"value":""}"#]).run("export as pdf", first) }
}

/// The router's deleting and paying requests stay not supported: the short-task flow never tries them, nor a question.
@Test func theGateKeepsOutWhatMustNeverBeGuessed() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../scripts/router-eval.json")
    guard case .router(let router) = try EvalFile.decode(try Data(contentsOf: url)) else { Issue.record("router file"); return }
    let guarded = router.filter { !Set($0.tags).isDisjoint(with: ["destructive", "pays"]) }
    #expect(guarded.count >= 9)
    for c in guarded { #expect(!ShortTaskGate.mayTry(c.say), "\(c.say)") }
    let table: [(String, Bool)] = [
        ("call mom", false), ("facetime emily", false), ("what's the weather tomorrow", false), ("text sam I'm late", false),
        ("quit pages", false), ("uh show the sidebar", true), ("make the text bigger", true), ("export this as a pdf", true),
        ("um can you turn on word wrap", true),
    ]
    for (say, want) in table { #expect(ShortTaskGate.mayTry(say) == want, "\(say)") }
}

@Test func shortTasksAreOnUnlessTheConfigTurnsThemOff() throws {
    let rows: [(String, Bool)] = [(#"{}"#, true), (#"{"shortTasks":false}"#, false), (#"{"shortTasks":"no"}"#, true)]
    for (json, on) in rows { #expect(try AppConfig.load(from: Data(json.utf8), environment: [:]).shortTasks == on, "\(json)") }
}
