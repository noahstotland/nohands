import Testing
import Foundation
import NoHandsCore
@testable import NoHandsMac

/// The shipped recording replayed through the real `TaskRunner`: the bench end to end with no model and no desktop.
@MainActor @Test func replayScoresPassFailAndFalseDone() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let scenarios = try ScenarioFile.load(Data(contentsOf: root.appendingPathComponent("scripts/task-bench.json")), run: 1)
    let scripts = try BenchRecording.load(Data(contentsOf: root.appendingPathComponent("scripts/task-bench-replay.json")))
    let runs = await TaskBenchDriver.replay(scenarios: scenarios, scripts: scripts, runs: 2, model: "claude-haiku-5-5",
                                            config: AppConfig())
    let got = Dictionary(grouping: runs, by: \.scenario).mapValues { $0.map(\.verdict) }
    #expect(got == ["web-example-link": [.pass, .pass], "web-no-video": [.fail, .fail], "web-copy-heading": [.falseDone, .falseDone]])
    let link = try #require(runs.first { $0.scenario == "web-example-link" })
    #expect(link.end == .done && link.steps == 2 && link.tokens == TokenCount(calls: 2, input: 3600, cacheRead: 12200, output: 110))
    #expect(link.phases.observe != nil && link.phases.model != nil && link.phases.act != nil && link.phases.settle != nil)
    #expect(runs.first { $0.scenario == "web-no-video" }?.end == .stuck)
    let report = BenchReport(date: "d", loop: "l", model: "claude-haiku-5-5", runsPerScenario: 2, prices: .builtIn, runs: runs)
    #expect(report.overall.passes == 2 && report.overall.falseDone == 2 && report.overall.meanCost != nil)
}

/// A question stops the task as `asked` (the bench never answers), and running out of replies ends it stuck.
@MainActor @Test func replayEndsAskedAndOutOfReplies() async throws {
    let screen = ReplayScreenFrame(app: "TextEdit", windowTitle: "Untitled", elements: [.init(role: "AXButton", title: "OK")])
    let ask = ReplayScript(scenario: "ask", replies: [#"{"intent":"which address?","status":"ask","actions":[]}"#], screens: [screen])
    let short = ReplayScript(scenario: "short", replies: [#"{"intent":"look","status":"continue","actions":[{"kind":"look"}]}"#],
                             screens: [screen])
    func scenario(_ name: String, _ expect: ScenarioExpect) -> TaskScenario {
        TaskScenario(name: name, goal: "Make a new TextEdit document and type the address", start: .app("TextEdit"), ready: [],
                     success: [.appFront("TextEdit")], maxSteps: 4, expect: expect)
    }
    let runs = await TaskBenchDriver.replay(scenarios: [scenario("ask", .ask), scenario("short", .done)], scripts: [ask, short],
                                            runs: 1, model: "m", config: AppConfig())
    #expect(runs.map(\.end) == [.asked, .stuck])
    #expect(runs.map(\.verdict) == [.pass, .unclaimed])
}
