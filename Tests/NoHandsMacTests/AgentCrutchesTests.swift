import Testing
import CoreGraphics
import Foundation
import NoHandsCore
@testable import NoHandsMac

/// Plan A4: the agent harness runs a capable model's calls and text as it wrote them, and never plans; the classic
/// harness keeps every small-model fix. Each case runs on both harnesses.

/// A Claude backend whose conversation is refused as malformed, so the task falls back to the step loop, which may
/// ask for a plan; counts the plan requests.
private actor Refusing: IntentResolving, ConversationTransport {
    private(set) var plans = 0
    nonisolated var conversation: (any ConversationTransport)? { self }
    func plan(goal: String) async throws -> TaskPlan? { plans += 1; return nil }
    func resolve(_ request: StepRequest) async throws -> IntentStep { IntentStep(intent: "played", status: .done, actions: []) }
    func turn(body: Data) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { $0.finish(throwing: IntentError.http(400, "invalid_request_error")) }
    }
    func record(_ usage: ClaudeUsage?) {}
}

@MainActor private func runner(_ resolver: any IntentResolving, agent: Bool, input: FakeInput, ax: FakeElements,
                               overlay: FakeOverlay) -> TaskRunner {
    let audio = FakeAudio(), clock = FakeClock()
    ax.front = "Safari"
    ax.elements = [UIElementInfo(id: 1, frame: CGRect(x: 100, y: 40, width: 80, height: 30), title: "Reload", role: "AXButton")]
    var config = AppConfig()
    config.intentBackend = .claude
    config.anthropicAPIKey = "test-key"
    config.confirmDone = false
    config.taskScreenshots = false
    config.agentHarness = agent ? .agent : .classic
    let executor = ActionExecutor(input: input, ax: ax, overlay: overlay, config: config, frontTimeout: .milliseconds(100), audio: audio)
    let r = TaskRunner(config: config, resolver: resolver, executor: executor,
                       observer: ScreenObserver(ax: ax, maxElements: config.maxObservedElements, audio: audio),
                       overlay: overlay, sleep: { _ in }, now: { clock.now() }, random: { 0 })
    r.conversationLedger = ConversationLedger()
    return r
}

@MainActor @Test func theAgentHarnessRunsTheModelsCallsAndTextAsWrittenAndNeverPlans() async {
    let sentences = "Opened the page and checked it twice. " + String(repeating: "Every link on it works as expected. ", count: 8)
    let done = sentences.trimmingCharacters(in: .whitespaces)
    for agent in [false, true] {
        // A typed address and its Return: the classic loop opens it and drops the Return (NH-90); the agent's run.
        let (type, enter) = agent ? ((name: "type_text", input: #"{"text":"example.com"}"#), (name: "press_key", input: #"{"key":"return"}"#))
            : ((name: "act", input: #"{"kind":"type_text","text":"example.com"}"#), (name: "act", input: #"{"kind":"press_key","key":"return"}"#))
        let claude = ScriptedClaude([.calls([type, enter]), .calls([(name: "done", input: #"{"summary":"\#(done)"}"#)])])
        let input = FakeInput(), ax = FakeElements(), overlay = FakeOverlay()
        let outcome = await runner(claude, agent: agent, input: input, ax: ax, overlay: overlay).run(goal: "go to example.com", mode: .command)
        #expect(ax.opened.map(\.url.absoluteString) == (agent ? [] : ["https://example.com"]), "agent \(agent)")
        #expect(input.calls.contains("type:example.com") == agent && input.chords.isEmpty == !agent, "agent \(agent)")
        // A long summary: cut at 200 on the classic loop; the agent's first sentence on the row, all of it on the panel.
        #expect(outcome == .done(agent ? "Opened the page and checked it twice." : String(done.prefix(200))), "agent \(agent)")
        #expect(overlay.answers.map(\.text) == (agent ? [done] : []), "agent \(agent)")

        // A planned goal that falls back to the step loop: only the classic harness asks for a plan (one request more).
        let refusing = Refusing()
        _ = await runner(refusing, agent: agent, input: FakeInput(), ax: FakeElements(), overlay: FakeOverlay())
            .run(goal: "play the latest outdoor boys video on youtube", mode: .command)
        #expect(await refusing.plans == (agent ? 0 : 1), "agent \(agent)")
    }
}
