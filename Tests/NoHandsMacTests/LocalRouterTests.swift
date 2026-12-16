import Testing
import Foundation
import os
import NoHandsCore
@testable import NoHandsMac

private struct SilentASR: Transcribing { func transcribe(_ samples: [Float]) async throws -> String { "" } }

/// The router's model: answers `answer`, or the first command offered when `answer` is "first command", or waits until
/// cancelled when `answer` is nil. Counts its calls and opens `entered` on each.
private struct FakeRouterModel: PromptRunning {
    let answer: String?
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let entered = Gate()
    var model: String { "fake" }
    func run(_ prompt: ModelPrompt) async throws -> String {
        calls.withLock { $0 += 1 }
        entered.open()
        guard let answer else {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            throw IntentError.cancelled
        }
        guard answer == "first command" else { return answer }
        let offered = prompt.user.split(separator: "\n").first { $0.hasPrefix("Commands: ") }?.dropFirst(10)
        let first = offered?.components(separatedBy: " | ").first ?? ""
        return #"{"route":"command","command":"\#(first)"}"#
    }
}

@MainActor private struct RouterRig {
    var pipeline: VoicePipeline
    var input: FakeInput
    var overlay: FakeOverlay
    var skills: [StubSkill]
    var last: PromptStatus? { overlay.reports.last?.status }
}

@MainActor private func rig(_ model: FakeRouterModel, extra: [StubSkill] = []) -> RouterRig {
    let input = FakeInput(), ax = FakeElements(), overlay = FakeOverlay()
    let skills = [StubSkill("app.open"), StubSkill("messages.send")] + extra
    let executor = ActionExecutor(input: input, ax: ax, overlay: overlay, config: AppConfig(), frontTimeout: .milliseconds(100),
                                  menus: FakeMenus([]), skills: SkillRunner(registry: SkillRegistry(skills), grants: FakeGrants()))
    var config = AppConfig()
    config.intentBackend = .local   // localTasks is `router` by default
    let p = VoicePipeline(config: config, transcriber: SilentASR(), resolver: OllamaIntentResolver(config: config),
                          executor: executor, overlay: overlay, ax: ax)
    p.frontmostBundleID = { nil }
    p.routerModel = { _ in model }
    return RouterRig(pipeline: p, input: input, overlay: overlay, skills: skills)
}

private func now() -> LatencyTrace {
    var t = LatencyTrace()
    t.speechEnd = .now
    t.asrDone = .now
    return t
}

@MainActor @Test func aRequestTheGrammarMissesRunsWhatTheRouterChoseBehindTheGuards() async {
    // (router answer, the row's last status, runs of app.open and messages.send)
    let rows: [(String, PromptStatus, [Int])] = [
        (#"{"route":"skill","skill":"app.open","fields":{"app":"Notes"}}"#, .done("done"), [1, 0]),
        // A send with no recipient said is never guessed: nothing runs.
        (#"{"route":"skill","skill":"messages.send","fields":{"recipient":"","body":"on my way","wording":"literal"}}"#,
         .failed("say who it's for"), [0, 0]),
        // A send names a person: the writer's flow looks them up first, and with no contacts skill nothing is sent.
        (#"{"route":"skill","skill":"messages.send","fields":{"recipient":"sam","body":"I'm on my way","wording":"reported"}}"#,
         .failed(SkillRunner.unavailableLine), [0, 0]),
        (#"{"route":"skill","skill":"messages.send","fields":{"recipient":"sam","body":"on my way","wording":"literal"}}"#,
         .failed(SkillRunner.unavailableLine), [0, 0]),
        (#"{"route":"not_supported","reason":"no skill pays"}"#, .failed(ClaudeHandoff.localOnlyLine), [0, 0]),
        (#"{"route":"ignore"}"#, .ignored(""), [0, 0]),
        ("not json", .failed(PipelineText.didntCatch), [0, 0]),
    ]
    for (answer, status, runs) in rows {
        let model = FakeRouterModel(answer: answer)
        let r = rig(model)
        await r.pipeline.handle(transcript: "please do the thing for sam", trace: now())
        await r.pipeline.waitForTask()
        #expect(model.calls.withLock { $0 } == 1, "\(answer)")
        #expect(r.last == status, "\(answer)")
        #expect(r.skills.map(\.ran.count) == runs, "\(answer)")
        #expect(r.input.calls.isEmpty, "\(answer)")   // nothing typed or pressed
    }
    // A chosen command runs through the grammar as if it had been heard: the row shows the phrase it ran.
    let r = rig(FakeRouterModel(answer: "first command"))
    await r.pipeline.handle(transcript: "give me a new tab", trace: now())
    await r.pipeline.waitForTask()
    #expect(r.overlay.reports.last?.text == "new tab" && r.last == .done(""))
    #expect(!r.input.calls.isEmpty)
}

@MainActor @Test func aSpokenStopCancelsTheRouterCallAndNothingRuns() async {
    let model = FakeRouterModel(answer: nil)
    let r = rig(model)
    await r.pipeline.handle(transcript: "please do the thing for sam", trace: now())
    #expect(r.pipeline.isTaskActive)   // the call holds the task slot, so the next words reach the stop lane
    await model.entered.wait()
    let asked = ContinuousClock.now
    await r.pipeline.handle(transcript: "stop", trace: now())
    await r.pipeline.waitForTask()
    #expect(asked.duration(to: .now) < .seconds(1))
    #expect(!r.pipeline.isTaskActive)
    #expect(r.skills.allSatisfy(\.ran.isEmpty) && !r.input.calls.contains { !$0.hasPrefix("release") })
    #expect(r.overlay.reports.contains { $0.status == .stopped(PipelineText.stopped) })
}

/// The writer's question about the recipient (L3) takes the next words as its answer: they are never routed, and the
/// draft then names the person the answer picked. A stop on the card sends nothing.
@MainActor @Test func theAnswerToWhichPersonIsTakenNotRouted() async {
    let model = FakeRouterModel(answer: #"{"route":"skill","skill":"messages.send","fields":{"recipient":"emily","body":"running late","wording":"literal"}}"#)
    let two = [SkillCandidate(id: "1", label: "Emily Benchley", handles: [SkillHandle(.phone, "+15550100199")], score: 100),
               SkillCandidate(id: "2", label: "Emily Chen", handles: [SkillHandle(.phone, "+15550100155")], score: 100)]
    let r = rig(model, extra: [StubSkill("contacts.find", result: .needsChoice("which Emily?", options: two))])
    await r.pipeline.handle(transcript: "text emily running late", trace: now())
    for _ in 0..<200 where !r.pipeline.writerAnswer.isWaiting { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(r.last == .running("which one: Emily Benchley or Emily Chen?"))
    await r.pipeline.handle(transcript: "the second one", trace: now())
    for _ in 0..<200 where r.overlay.cards.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(r.overlay.cards.last?.title.contains("Emily Chen") == true)
    await r.pipeline.handle(transcript: "stop", trace: now())
    await r.pipeline.waitForTask()
    #expect(model.calls.withLock { $0 } == 1)
    #expect(r.overlay.reports.contains { $0.text == "the second one" && $0.status == .done("the second one") })
    #expect(r.skills[1].ran.isEmpty)
}
