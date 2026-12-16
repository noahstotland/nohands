import Testing
import Foundation
import os
import NoHandsCore
@testable import NoHandsMac

private struct SilentASR: Transcribing { func transcribe(_ samples: [Float]) async throws -> String { "" } }

/// The router's model for speculative start: answers `answer` (or waits until cancelled when nil), records the words of
/// each call and how many calls saw their cancellation.
private struct ScriptedRouter: PromptRunning {
    let answer: String?
    let asked = OSAllocatedUnfairLock<[String]>(initialState: [])
    let cancelled = OSAllocatedUnfairLock(initialState: 0)
    let done = OSAllocatedUnfairLock(initialState: 0)
    var model: String { "fake" }
    func run(_ prompt: ModelPrompt) async throws -> String {
        asked.withLock { $0.append(prompt.user) }
        guard let answer else {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            cancelled.withLock { $0 += 1 }
            throw IntentError.cancelled
        }
        done.withLock { $0 += 1 }
        return answer
    }
    var calls: Int { asked.withLock { $0.count } }
}

@MainActor private func rig(_ model: ScriptedRouter) -> (VoicePipeline, FakeOverlay, FakeInput, StubSkill) {
    let input = FakeInput(), ax = FakeElements(), overlay = FakeOverlay()
    let open = StubSkill("app.open")
    let executor = ActionExecutor(input: input, ax: ax, overlay: overlay, config: AppConfig(), frontTimeout: .milliseconds(100),
                                  menus: FakeMenus([]), skills: SkillRunner(registry: SkillRegistry([open]), grants: FakeGrants()))
    var config = AppConfig()
    config.intentBackend = .local
    let p = VoicePipeline(config: config, transcriber: SilentASR(), resolver: OllamaIntentResolver(config: config),
                          executor: executor, overlay: overlay, ax: ax)
    p.frontmostBundleID = { nil }
    p.routerModel = { _ in model }
    return (p, overlay, input, open)
}

private func trace() -> LatencyTrace {
    var t = LatencyTrace()
    t.speechEnd = .now
    t.asrDone = .now
    return t
}

@MainActor private func until(_ done: () -> Bool) async {
    for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
}

private let openNotes = #"{"route":"skill","skill":"app.open","fields":{"app":"Notes"}}"#
private let words = "please get the notes app going"

@MainActor @Test func theCallStartedAtThePauseIsUsedAndNothingActsBeforeTheEnd() async {
    let model = ScriptedRouter(answer: openNotes)
    let (p, overlay, input, open) = rig(model)
    p.partialHeard(PartialTranscript(text: words, stable: words, atPause: true), trace: trace())
    await until { model.done.withLock { $0 } == 1 }
    // The answer is back, and it opens an app: nothing ran, nothing was shown or logged while the user may go on.
    #expect(open.ran.isEmpty && input.calls.isEmpty && overlay.reports.isEmpty && overlay.huds.isEmpty && overlay.cards.isEmpty)
    await p.handle(transcript: "Please get the Notes app going.", trace: trace())
    await p.waitForTask()
    #expect(model.calls == 1)   // the same words: no second call
    #expect(open.ran.count == 1 && overlay.reports.last?.status == .done("done"))
}

@MainActor @Test func speechThatGoesOnCancelsTheCallAndTheMergedWordsAreRoutedAfresh() async {
    let model = ScriptedRouter(answer: nil)
    let (p, overlay, _, open) = rig(model)
    p.partialHeard(PartialTranscript(text: words, stable: words, atPause: true), trace: trace())
    await until { model.calls == 1 }
    let more = words + " and then"
    p.partialHeard(PartialTranscript(text: more, stable: words), trace: trace())
    await until { model.cancelled.withLock { $0 } == 1 }
    #expect(model.cancelled.withLock { $0 } == 1)
    #expect(overlay.reports.isEmpty && overlay.huds.isEmpty && open.ran.isEmpty)   // the cancelled read left nothing
    // The merged words get their own call (here it hangs: a spoken stop ends it, and nothing runs).
    await p.handle(transcript: words + " and then a new note", trace: trace())
    await until { model.calls == 2 }
    #expect(model.asked.withLock { $0 }.last?.contains("and then a new note") == true)
    await p.handle(transcript: "stop", trace: trace())
    await p.waitForTask()
    #expect(open.ran.isEmpty)
}

@MainActor @Test func aStopOrOtherWordsDuringSpeculationCancelTheCallAndRunNothingOfIt() async {
    for closing in ["stop", "new tab"] {
        let model = ScriptedRouter(answer: nil)
        let (p, _, _, open) = rig(model)
        p.partialHeard(PartialTranscript(text: words, stable: words, atPause: true), trace: trace())
        await until { model.calls == 1 }
        await p.handle(transcript: closing, trace: trace())
        await until { model.cancelled.withLock { $0 } == 1 }
        await p.waitForTask()
        #expect(model.cancelled.withLock { $0 } == 1, "\(closing)")
        #expect(model.calls == 1 && open.ran.isEmpty, "\(closing)")
    }
}
