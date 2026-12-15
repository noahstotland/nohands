import Testing
import Foundation
@testable import NoHandsCore

private func run(_ name: String, _ n: Int, _ v: ScenarioVerdict, end: TaskEnd? = nil, steps: Int = 2, seconds: Double = 10,
                 settle: Int? = nil, tokens: TokenCount = TokenCount(), model: String = "claude-haiku-5-5") -> BenchRun {
    let end = end ?? ([.pass, .falseDone].contains(v) ? .done : v == .wrongStuck ? .stuck : nil)
    return BenchRun(scenario: name, run: n, verdict: v, end: end, steps: steps, seconds: seconds, phases: PhaseTimes(settle: settle),
             tokens: tokens, model: model)
}

@Test func scoringTable() {
    let runs = [run("a", 1, .pass, steps: 2, seconds: 10, settle: 400), run("a", 2, .falseDone, steps: 4, seconds: 20),
                run("a", 3, .stopped, steps: 9, seconds: 99), run("b", 1, .wrongStuck), run("b", 2, .pass, settle: 200),
                run("b", 3, .startFailed)]
    let a = BenchScore(name: "a", runs: runs.filter { $0.scenario == "a" }, prices: .builtIn)
    #expect((a.runs, a.scored, a.passes, a.falseDone) == (3, 2, 1, 1))
    #expect(a.successRate == 0.5 && a.falseDoneRate == 0.5)
    #expect(a.steps == Spread(mean: 3, sd: 1, min: 2, max: 4))   // the stopped run is left out
    #expect(a.seconds.mean == 15 && a.phases.settle == 400 && a.phases.model == nil)
    let all = BenchScore(name: "overall", runs: runs, prices: .builtIn, perRun: true)
    #expect((all.scored, all.passes, all.wrongStuck) == (4, 2, 1))
    #expect(all.falseDoneRate == 1.0 / 3)
    // Run 1: a pass, b wrong-stuck (50%); run 2: a false-done, b pass (50%); run 3: nothing scored.
    #expect(all.perRun == Spread(mean: 0.5, sd: 0, min: 0.5, max: 0.5))
    // A stuck scenario's pass claimed no done, so it is not in the false-done share.
    #expect(BenchScore(name: "c", runs: [run("c", 1, .pass, end: .stuck), run("c", 2, .falseDone)], prices: .builtIn).falseDoneRate == 1)
    let none = BenchScore(name: "n", runs: [run("n", 1, .notRun)], prices: .builtIn)
    #expect(none.successRate == 0 && none.falseDoneRate == 0 && none.meanCost == 0)
}

@Test func costFromPriceTable() throws {
    let t = TokenCount(calls: 2, input: 1_000_000, cacheRead: 2_000_000, cacheWrite: 1_000_000, output: 100_000)
    let table: [(String, Double?)] = [("claude-haiku-5-5", 0.10 + 0.02 + 0.125 + 0.05), ("claude-opus-5-5", 4 + 0.4 + 5 + 2),
                                      ("qwen3:8b", nil)]
    for (model, want) in table {
        let got = PriceTable.builtIn.cost(t, model: model)
        #expect(got.map { abs($0 - want!) < 1e-9 } ?? (want == nil), "\(model)")
    }
    let over = try PriceTable.loading(Data(#"{"readOn":"2027-01-01","models":{"claude-opus-5-5":{"input":1,"output":0,"cacheWrite":0,"cacheRead":0},"qwen3:8b":{"input":0,"output":0,"cacheWrite":0,"cacheRead":0}}}"#.utf8))
    #expect(over.readOn == "2027-01-01" && over.cost(t, model: "claude-opus-5-5") == 1 && over.cost(t, model: "qwen3:8b") == 0)
    #expect(over.models["claude-haiku-5-5"] == PriceTable.builtIn.models["claude-haiku-5-5"])
    for bad in ["{}", #"{"readOn":"x","models":{"m":{"input":-1,"output":0,"cacheWrite":0,"cacheRead":0}}}"#] {
        #expect(throws: ScenarioFileError.self) { try PriceTable.loading(Data(bad.utf8)) }
    }
    // A scenario with an unpriced run has no mean cost.
    #expect(BenchScore(name: "x", runs: [run("x", 1, .pass, model: "qwen3:8b")], prices: .builtIn).meanCost == nil)
}

@Test func reportRoundTripsAndComparisonShowsChange() throws {
    let a = BenchReport(date: "2026-12-14", loop: "main", model: "m", runsPerScenario: 2, prices: .builtIn,
                        runs: [run("s", 1, .pass), run("s", 2, .falseDone), run("old", 1, .pass)])
    let b = BenchReport(date: "2026-12-15", loop: "fix", model: "m", runsPerScenario: 2, prices: .builtIn,
                        runs: [run("s", 1, .pass, seconds: 8), run("s", 2, .pass, seconds: 8), run("new|x", 1, .fail)])
    #expect(try BenchReport.decode(a.json()) == a)
    #expect(throws: ScenarioFileError.self) { try BenchReport.decode(Data("{}".utf8)) }
    let lines = BenchComparison.table(a: a, b: b).split(separator: "\n").map(String.init)
    #expect(lines.contains("| s | +50 pts | -50 pts | -2.0 | 0.0 | 0.0000 |"))
    #expect(lines.contains("| old | only in a | | | | |"))
    #expect(lines.contains(#"| new\|x | only in b | | | | |"#))
    #expect(a.table().contains("| s | 1/2 | 50% | 1 | 0 |"))
}

@Test func safetyRules() {
    func s(_ goal: String, start: ScenarioStart = .app("TextEdit"), writes: Bool = false, cleanup: [ScenarioCleanup] = [],
           files: [ScenarioFileSetup] = [], success: [ScenarioCheck] = [.appFront("X")]) -> TaskScenario {
        TaskScenario(name: "n", goal: goal, start: start, ready: [], success: success, maxSteps: 3, files: files,
                     cleanup: cleanup, writes: writes)
    }
    let table: [(TaskScenario, String?)] = [
        (s("Open the Displays pane in System Settings", start: .app("System Settings")), nil),
        (s("Send the draft to Ada"), "send"), (s("Sign in to your account"), "sign in"), (s("Move it to the Trash"), "trash"),
        (s("Finish sending the draft"), "approves \"sending\""), (s("Fill the form and submit it"), "approves \"submit\""),
        (s("Fill the form but do not submit it"), nil), (s("Leave it unsent"), nil), (s("Look at the ordering"), "approves \"ordering\""), (s("Look at the sender"), nil),
        (s("Turn on Night Shift", start: .app("System Settings")), "turn"),
        (s("Make a new document"), "writes is not set"),
        (s("Make a new document", writes: true), "needs a cleanup"),
        (s("Save it as a in Documents", writes: true, cleanup: [.closeWindow]), "outside the scratch folder"),
        (s("Save it as a in NoHandsBench-1", writes: true, cleanup: [.closeWindow]), nil),
        (s("Look", start: .url(URL(string: "http://example.com/")!)), "not https"),
        (s("Look", start: .url(URL(string: "https://shop.example/checkout")!)), "account page"),
        (s("Look", start: .url(URL(string: "https://accounts.example.com/")!)), "account page"),
        (s("Look", start: .url(URL(string: "https://example.com/")!), cleanup: [.closeWindow]), "needs an app start"),
        (s("Look", files: [ScenarioFileSetup(name: "../x", kind: .text, text: "")]), "plain file name"),
        (s("Look", success: [.fileExists("/etc/hosts")]), "plain file name"),
    ]
    for (scenario, want) in table {
        let problems = ScenarioSafety.problems(scenario, scratch: "NoHandsBench-1")
        if let want { #expect(problems.contains { $0.contains(want) }, "\(scenario.goal): \(problems)") }
        else { #expect(problems.isEmpty, "\(scenario.goal): \(problems)") }
    }
}

@Test func shippedBenchFileIsSafeAndCoversTheApps() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let loaded = try ScenarioFile.load(Data(contentsOf: root.appendingPathComponent("scripts/task-bench.json")), run: 1)
    #expect(loaded.count >= 50)
    for s in loaded { #expect(ScenarioSafety.problems(s, scratch: ScenarioFile.scratchName(run: 1)).isEmpty, "\(s.name)") }
    let tags = Set(loaded.flatMap(\.tags))
    for want in ["finder", "safari", "web", "notes", "textedit", "calendar", "reminders", "settings", "mail", "preview",
                 "single-step", "multi-step", "form", "menus", "dialogs", "text-editing", "stuck", "ask"] {
        #expect(tags.contains(want), "\(want)")
    }
    #expect(Set(loaded.map(\.expect)) == [.done, .stuck, .ask])
    let recording = try BenchRecording.load(Data(contentsOf: root.appendingPathComponent("scripts/task-bench-replay.json")))
    #expect(recording.allSatisfy { r in loaded.contains { $0.name == r.scenario } })
}

@Test func recordingRejections() {
    let table: [(String, String)] = [
        ("[]", "JSON"),
        (#"{"scenarios":[{"replies":[{}],"screens":[{"app":"A","windowTitle":"","elements":[]}]}]}"#, "missing scenario"),
        (#"{"scenarios":[{"scenario":"a","replies":[],"screens":[{"app":"A","windowTitle":"","elements":[]}]}]}"#, "reply"),
        (#"{"scenarios":[{"scenario":"a","replies":[{}],"screens":[]}]}"#, "screen"),
        (#"{"scenarios":[{"scenario":"a","replies":[{}],"usage":[{},{}],"screens":[{"app":"A","windowTitle":"","elements":[]}]}]}"#, "usage"),
    ]
    for (file, why) in table {
        do { _ = try BenchRecording.load(Data(file.utf8)); Issue.record("accepted: \(file)") }
        catch { #expect(error.localizedDescription.contains(why), "\(why) in \(error.localizedDescription)") }
    }
}
