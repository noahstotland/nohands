import Testing
import CoreGraphics
import Foundation
import os
import NoHandsCore
@testable import NoHandsMac

private struct SilentASR: Transcribing { func transcribe(_ samples: [Float]) async throws -> String { "" } }

/// The local router: answers `not_supported` and counts its calls.
private struct NotSupported: PromptRunning {
    let calls = OSAllocatedUnfairLock(initialState: 0)
    var model: String { "fake" }
    func run(_ prompt: ModelPrompt) async throws -> String {
        calls.withLock { $0 += 1 }
        return #"{"route":"not_supported","reason":"no skill fits"}"#
    }
}

private func button(_ id: Int, _ title: String) -> UIElementInfo {
    UIElementInfo(id: id, frame: CGRect(x: 0, y: id * 40, width: 80, height: 30), title: title, role: "AXButton")
}

@MainActor private struct Rig {
    let pipeline: VoicePipeline
    let input: FakeInput
    let overlay: FakeOverlay
    let router: NotSupported
    var clicks: Int { input.calls.filter { $0.hasPrefix("click") }.count }
}

/// A pipeline on `backend` whose screen after k clicks is `screens[k]` (the last repeats), sharing `store`.
@MainActor private func rig(_ backend: IntentBackend, store: FakeRouteStore, screens: [[UIElementInfo]],
                            claude: ScriptedClaude) -> Rig {
    let input = FakeInput(), ax = FakeElements(), overlay = FakeOverlay()
    ax.front = "Safari"
    ax.elements = screens[0]
    ax.onWalk = { ax.elements = screens[min(input.calls.filter { $0.hasPrefix("click") }.count, screens.count - 1)] }
    var config = AppConfig()
    config.intentBackend = backend
    config.anthropicAPIKey = "sk-test"
    config.taskScreenshots = false
    config.settleMs = 0
    config.shortTasks = false   // the router's not_supported ends the request here
    let executor = ActionExecutor(input: input, ax: ax, overlay: overlay, config: config, frontTimeout: .milliseconds(100),
                                  menus: FakeMenus([]))
    let observer = ScreenObserver(ax: ax, maxElements: config.observedElementCap, audio: FakeAudio())
    let runner = TaskRunner(config: config, resolver: OllamaIntentResolver(config: config), executor: executor, observer: observer,
                            overlay: overlay, sleep: { _ in }, routes: store)
    let p = VoicePipeline(config: config, transcriber: SilentASR(), resolver: nil, executor: executor, overlay: overlay, ax: ax,
                          observer: observer, taskRunner: runner, routes: store)
    p.frontmostBundleID = { nil }
    let router = NotSupported()
    p.routerModel = { _ in router }
    p.handoffResolver = { _ in claude }
    return Rig(pipeline: p, input: input, overlay: overlay, router: router)
}

@MainActor private func say(_ r: Rig, _ words: String) async {
    var trace = LatencyTrace()
    trace.speechEnd = .now; trace.asrDone = .now
    await r.pipeline.handle(transcript: words, trace: trace)
    await r.pipeline.waitForTask()
}

/// Plan L9: the local side cannot do it, Claude does it once (hand-off, L6) and the task is compiled; the same request
/// on `local` then replays with no model call and no Claude request. A changed screen fails a step check, and the
/// request goes on to the router, which ends it with the not-supported line rather than a guess.
@MainActor @Test func aTaskClaudeFinishedOnceReplaysOnTheLocalBackendWithNoModel() async {
    let store = FakeRouteStore()
    let reports = button(1, "Reports"), archive = button(2, "Archive"), archived = button(2, "Archived")
    let screens = [[reports], [reports, archive], [reports, archived]]
    let click = { (n: Int) in (name: "act", input: #"{"kind":"click","target_kind":"label","target_number":\#(n)}"#) }
    let finished = (name: "done", input: #"{"summary":"Archived the reports"}"#)
    let claude = ScriptedClaude([.calls([click(1)]), .calls([click(2)]), .calls([finished])])
    let first = rig(.auto, store: store, screens: screens, claude: claude)
    await say(first, "tidy the reports")
    let turns = await claude.bodies.count
    #expect(first.clicks == 2 && first.router.calls.withLock { $0 } == 1 && turns == 3)
    #expect(store.routes.first?.compiled?.pattern == ["tidy", "the", "reports"])

    // (screens, clicks, router calls, the row's last status)
    let table: [([[UIElementInfo]], Int, Int, PromptStatus)] = [
        (screens, 2, 0, .done(#"done · [click "Archive" button] (2 steps)"#)),
        ([[reports], [reports, button(2, "Nope")]], 1, 1, .failed(ClaudeHandoff.localOnlyLine)),
    ]
    for (shown, clicks, routerCalls, status) in table {
        let unused = ScriptedClaude([])
        let local = rig(.local, store: store, screens: shown, claude: unused)
        await say(local, "Tidy the reports.")
        #expect(local.clicks == clicks, "\(status)")
        #expect(local.router.calls.withLock { $0 } == routerCalls, "\(status)")
        #expect(local.overlay.reports.last?.status == status)
        #expect(await unused.bodies.isEmpty, "\(status)")   // nothing sent to Claude
    }
}
