import Testing
import CoreGraphics
import Foundation
import os
import NoHandsCore
@testable import NoHandsMac

private struct SilentASR: Transcribing { func transcribe(_ samples: [Float]) async throws -> String { "" } }

/// The local router: one fixed answer, or an error (no local model running).
private struct OneAnswer: PromptRunning {
    let answer: Result<String, IntentError>
    let calls = OSAllocatedUnfairLock(initialState: 0)
    var model: String { "fake" }
    func run(_ prompt: ModelPrompt) async throws -> String {
        calls.withLock { $0 += 1 }
        return try answer.get()
    }
}

private let done = (name: "done", input: #"{"summary":"Handed over and done"}"#)

/// A request the local side cannot do (plan L6): on `auto` with a key it runs as a Claude task; on `local`, or `auto`
/// with no key, the row names what would enable it and no Claude request is made. A destructive request goes too.
@MainActor @Test func whatTheLocalSideCannotDoGoesToClaudeOnlyOnAutoWithAKey() async {
    let notSupported = Result<String, IntentError>.success(#"{"route":"not_supported","reason":"no skill buys"}"#)
    // (backend, key, router answer, the row's last status, Claude turns)
    let table: [(IntentBackend, Bool, Result<String, IntentError>, PromptStatus, Int)] = [
        (.local, true, notSupported, .failed(ClaudeHandoff.localOnlyLine), 0),
        (.local, true, .failure(.localUnavailable), .failed(PipelineText.hud(for: .localUnavailable)!), 0),
        (.auto, false, notSupported, .failed(ClaudeHandoff.noKeyLine), 0),
        (.auto, true, notSupported, .done("done · Handed over and done (1 step)"), 1),
        // No local model running: on `auto` with a key that, too, is something the local side cannot do.
        (.auto, true, .failure(.localUnavailable), .done("done · Handed over and done (1 step)"), 1),
        (.auto, true, .success(#"{"route":"ignore"}"#), .ignored(""), 0),
    ]
    for (backend, key, answer, status, turns) in table {
        let input = FakeInput(), ax = FakeElements(), overlay = FakeOverlay()
        ax.front = "Safari"
        var config = AppConfig()
        config.intentBackend = backend
        config.anthropicAPIKey = key ? "sk-test" : nil
        config.taskScreenshots = false
        let executor = ActionExecutor(input: input, ax: ax, overlay: overlay, config: config, frontTimeout: .milliseconds(100),
                                      menus: FakeMenus([]))
        let p = VoicePipeline(config: config, transcriber: SilentASR(), resolver: OllamaIntentResolver(config: config),
                              executor: executor, overlay: overlay, ax: ax)
        p.frontmostBundleID = { nil }
        let router = OneAnswer(answer: answer)
        p.routerModel = { _ in router }
        let claude = ScriptedClaude([.calls([done])])
        p.handoffResolver = { _ in claude }
        var trace = LatencyTrace()
        trace.speechEnd = .now; trace.asrDone = .now
        await p.handle(transcript: "buy the cheapest flight to denver", trace: trace)
        await p.waitForTask()
        let label = "\(backend) key=\(key) \(answer)"
        #expect(router.calls.withLock { $0 } == 1, "\(label)")
        #expect(overlay.reports.last?.status == status, "\(label)")
        #expect(await claude.bodies.count == turns, "\(label)")
    }
}

/// `privateCompose` (D5): a Claude request built after a thread read carries none of the thread's text and no memory
/// line; Claude reads a stand-in. Off, the read goes to Claude as before.
@MainActor @Test func withPrivateComposeAThreadReadNeverReachesClaude() async {
    let secret = "the surprise party is at Luigi's on Friday"
    let read = (name: "act", input: #"{"kind":"skill","skill":"messages.read_thread","fields":{"recipient":"Emily"}}"#)
    for keep in [true, false] {
        let input = FakeInput(), ax = FakeElements(), overlay = FakeOverlay()
        ax.front = "Messages"
        ax.elements = [UIElementInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 80, height: 30), title: "Emily", role: "AXButton")]
        var config = AppConfig()
        config.intentBackend = .claude
        config.anthropicAPIKey = "sk-test"
        config.taskScreenshots = false
        config.privateCompose = keep
        let thread = StubSkill("messages.read_thread", result: .value(.turns([SkillTurn(speaker: "Emily", text: secret)]), line: "read 1 message"))
        let executor = ActionExecutor(input: input, ax: ax, overlay: overlay, config: config, frontTimeout: .milliseconds(100),
                                      skills: SkillRunner(registry: SkillRegistry([thread]), grants: FakeGrants()))
        let claude = ScriptedClaude([.calls([read]), .calls([done])])
        let runner = TaskRunner(config: config, resolver: claude, executor: executor,
                                observer: ScreenObserver(ax: ax, maxElements: config.maxObservedElements, audio: FakeAudio()),
                                overlay: overlay, sleep: { _ in }, random: { 0 })
        runner.conversationLedger = ConversationLedger()
        _ = await runner.run(goal: "what did emily say about friday", mode: .command, memory: ["\"my boss\" is the contact \"Dana Whitfield\""])
        let bodies = await claude.bodies.joined()
        #expect(thread.ran.count == 1, "privateCompose \(keep)")   // the read still runs, on the Mac
        #expect(bodies.contains("Luigi") == !keep, "privateCompose \(keep)")
        #expect(bodies.contains("Dana Whitfield") == !keep, "privateCompose \(keep)")
        #expect(bodies.contains("kept there (privateCompose)") == keep, "privateCompose \(keep)")
        #expect(!executor.keepsPrivateReads)   // only for the run
    }
}
