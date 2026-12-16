import Testing
import CoreGraphics
import Foundation
import NoHandsCore
@testable import NoHandsMac

/// A Claude backend whose conversation turns are scripted streams; `resolve` is the classic loop's one step.
actor ScriptedClaude: IntentResolving, ConversationTransport {
    enum Reply {
        case calls([(name: String, input: String)], stop: String = "tool_use"), raw([String]), http(Int, String), hang
        case late([(name: String, input: String)])   // the calls, a moment after the request
        case held([(name: String, input: String)], TestGate)   // the calls, once the test opens the gate
    }
    private var replies: [Reply]
    private(set) var bodies: [String] = []
    private(set) var resolved = 0
    private(set) var recorded = 0
    /// Fed each turn's usage, as `ClaudeIntentResolver.record` feeds the app's meter.
    let meter: ClaudeUsageMeter?
    /// Called with each request's number as it is sent: what happens on screen while the model thinks.
    let onTurn: (@Sendable (Int) -> Void)?
    init(_ replies: [Reply], meter: ClaudeUsageMeter? = nil, onTurn: (@Sendable (Int) -> Void)? = nil) {
        self.replies = replies; self.meter = meter; self.onTurn = onTurn
    }

    nonisolated var conversation: (any ConversationTransport)? { self }
    func resolve(_ request: StepRequest) async throws -> IntentStep {
        resolved += 1
        return IntentStep(intent: "typed", status: .done, actions: [.typeText("classic")])
    }
    func record(_ usage: ClaudeUsage?) { recorded += 1; meter?.record(usage) }
    func turn(body: Data) -> AsyncThrowingStream<String, any Error> {
        bodies.append(String(decoding: body, as: UTF8.self))
        let reply = replies.isEmpty ? Reply.hang : replies.removeFirst()
        let turn = bodies.count
        onTurn?(turn)
        return AsyncThrowingStream { c in
            switch reply {
            case .calls(let calls, let stop): for l in Self.sse(calls, turn: turn, stop: stop) { c.yield(l) }; c.finish()
            case .raw(let lines): for l in lines { c.yield(l) }; c.finish()
            case .http(let status, let body): c.finish(throwing: IntentError.http(status, body))
            case .hang: c.yield(#"data: {"type":"message_start","message":{"usage":{"input_tokens":1}}}"#)   // never ends
            case .late(let calls):
                let lines = Self.sse(calls, turn: turn, stop: "tool_use")
                Task { try? await Task.sleep(for: .milliseconds(300)); for l in lines { c.yield(l) }; c.finish() }
            case .held(let calls, let gate):
                let lines = Self.sse(calls, turn: turn, stop: "tool_use")
                Task { await gate.wait(); for l in lines { c.yield(l) }; c.finish() }
            }
        }
    }

    /// One reply's event lines: each call a tool_use block whose input arrives in two deltas.
    static func sse(_ calls: [(name: String, input: String)], turn: Int, stop: String) -> [String] {
        func q(_ s: String) -> String { String(decoding: try! JSONEncoder().encode(s), as: UTF8.self) }
        var out = [#"data: {"type":"message_start","message":{"model":"claude-opus-5-5","usage":{"input_tokens":50,"cache_read_input_tokens":800}}}"#]
        for (i, c) in calls.enumerated() {
            let half = c.input.index(c.input.startIndex, offsetBy: c.input.count / 2)
            // "computer:left_click" is a member of the computer-use toolset (plan V6).
            let (name, set) = c.name.hasPrefix("computer:") ? (String(c.name.dropFirst(9)), #","toolset_name":"computer""#) : (c.name, "")
            out += [#"data: {"type":"content_block_start","index":\#(i),"content_block":{"type":"tool_use","id":"t\#(turn)_\#(i)","name":"\#(name)"\#(set),"input":{}}}"#,
                    #"data: {"type":"content_block_delta","index":\#(i),"delta":{"type":"input_json_delta","partial_json":\#(q(String(c.input[..<half])))}}"#,
                    #"data: {"type":"content_block_delta","index":\#(i),"delta":{"type":"input_json_delta","partial_json":\#(q(String(c.input[half...])))}}"#,
                    #"data: {"type":"content_block_stop","index":\#(i)}"#]
        }
        return out + [#"data: {"type":"message_delta","delta":{"stop_reason":"\#(stop)"},"usage":{"output_tokens":30}}"#,
                      #"data: {"type":"message_stop"}"#]
    }
}

@MainActor private func runner(_ claude: ScriptedClaude, input: FakeInput, ledger: ConversationLedger = ConversationLedger(),
                               shots: FakeScreenshots? = FakeScreenshots(), confirmDone: Bool = false, maxSteps: Int = 12,
                               ax: FakeElements = FakeElements(), routes: FakeRouteStore? = nil, dailyCap: Double? = nil,
                               harness: AgentHarness = .classic, watcher: FakeWatcher? = nil,
                               sleep: @escaping @Sendable (Duration) async -> Void = { _ in }) -> TaskRunner {
    let overlay = FakeOverlay(), audio = FakeAudio(), clock = FakeClock()
    ax.front = "Safari"
    ax.elements = [UIElementInfo(id: 1, frame: CGRect(x: 100, y: 40, width: 80, height: 30), title: "Reload", role: "AXButton")]
    var config = AppConfig()
    config.intentBackend = .claude
    config.anthropicAPIKey = "test-key"
    config.confirmDone = confirmDone
    config.maxTaskSteps = maxSteps
    config.taskScreenshots = shots != nil
    config.claudeDailyCapUSD = dailyCap
    config.agentHarness = harness
    let executor = ActionExecutor(input: input, ax: ax, overlay: overlay, config: config, frontTimeout: .milliseconds(100), audio: audio)
    let r = TaskRunner(config: config, resolver: claude, executor: executor,
                       observer: ScreenObserver(ax: ax, maxElements: config.maxObservedElements, audio: audio, watcher: watcher),
                       overlay: overlay, sleep: sleep, now: { clock.now() }, random: { 0 }, screenshots: shots, routes: routes)
    r.conversationLedger = ledger
    return r
}

private let typeA = (name: "act", input: #"{"kind":"type_text","text":"alpha"}"#)
private let typeB = (name: "act", input: #"{"kind":"type_text","text":"beta","expect":{"window_title":"nowhere"}}"#)
private let done = (name: "done", input: #"{"summary":"Typed both"}"#)

@MainActor @Test func aThreeStepTaskRunsAsOneGrowingConversation() async {
    let claude = ScriptedClaude([.calls([typeA]), .calls([typeB]), .calls([done])])
    let input = FakeInput()
    #expect(await runner(claude, input: input).run(goal: "type alpha then beta", mode: .command) == .done("Typed both"))
    let (bodies, resolved, recorded) = (await claude.bodies, await claude.resolved, await claude.recorded)
    #expect(bodies.count == 3 && resolved == 0 && recorded == 3)
    #expect(input.calls.filter { $0.hasPrefix("type:") } == ["type:alpha", "type:beta"])
    // Each request is the one before it plus the reply and a results turn; nothing earlier is rewritten.
    for i in 1..<bodies.count { #expect(bodies[i].hasPrefix(String(bodies[i - 1].dropLast(2))), "request \(i + 1)") }
    #expect(bodies.allSatisfy { $0.contains(#""type":"image""#) })
    #expect(bodies[1].contains(#""tool_use_id":"t1_0","content":"ok"#))
    #expect(bodies[2].contains("expectation missed: window title does not contain"))
}

@MainActor @Test func theTaskCapAndTheDailyCapEachEndATaskBeforeItsNextRequest() async {
    // A scripted turn on Claude Opus 5.5: 50 input, 800 cache read, 30 output. Fast mode (agent row) weighs it
    // (50 + 800 × 0.05 + 30 × 5) × 2 = 480 input-equivalent tokens; at standard speed it costs $0.00096.
    let agent = AgentSettings(model: "claude-opus-5-5", effort: "low", fastMode: true, maxSteps: 40, taskTokenCap: 900)
    let early = ClaudeUsage(inputTokens: 1_000, cacheReadTokens: 0, cacheWriteTokens: 0, model: "claude-opus-5-5")   // $0.004
    // (agent settings, daily cap in dollars, a call already made today, requests sent, line the task ends with)
    let table: [(AgentSettings?, Double?, ClaudeUsage?, Int, String)] = [
        (agent, nil, nil, 2, agent.taskSpend.stopLine),
        (nil, 0.0015, nil, 2, ClaudeDailyCap.line(today: ClaudeUsageTotal().adding(early), capUSD: 0.0015)!),
        (nil, 0.003, early, 0, ClaudeDailyCap.line(today: ClaudeUsageTotal().adding(early), capUSD: 0.003)!),
    ]
    for (i, (settings, cap, before, sent, line)) in table.enumerated() {
        let meter = ClaudeUsageMeter()
        if let before { meter.record(before) }
        // The agent settings come with the agent harness, so its calls are the typed tools (plan A2).
        let typed = [(name: "type_text", input: #"{"text":"alpha"}"#), (name: "type_text", input: #"{"text":"beta"}"#)]
        let (first, second) = settings == nil ? (typeA, typeB) : (typed[0], typed[1])
        let claude = ScriptedClaude([.calls([first]), .calls([second]), .calls([done])], meter: meter)
        let input = FakeInput()
        let r = runner(claude, input: input, shots: nil, dailyCap: cap)
        r.agent = settings
        r.meter = meter
        #expect(await r.run(goal: "type alpha then beta", mode: .command) == .failed(line), "row \(i)")
        let bodies = await claude.bodies
        // The request in flight when the total crossed the cap finished and its call ran; no further request went out.
        #expect(bodies.count == sent && input.calls.filter { $0.hasPrefix("type:") } == Array(["type:alpha", "type:beta"].prefix(sent)), "row \(i)")
        if settings != nil {
            #expect(bodies.allSatisfy { $0.contains(#""effort":"low""#) && $0.contains(#""speed":"fast""#) })
            #expect(bodies[1].contains("Step 2 of 40"))
        }
    }
}

@MainActor @Test func aCallTheGuardsRefuseDoesNotRunNorDoTheCallsAfterIt() async {
    let close = (name: "act", input: #"{"kind":"close_app","app_name":"Safari"}"#)
    let claude = ScriptedClaude([.calls([close, typeA]), .calls([done])])
    let input = FakeInput()
    #expect(await runner(claude, input: input, shots: nil).run(goal: "type alpha", mode: .command) == .done("Typed both"))
    let bodies = await claude.bodies
    #expect(input.calls.filter { $0.hasPrefix("type:") }.isEmpty)
    #expect(bodies[1].contains(#""tool_use_id":"t1_0","content":"FAILED: blocked: close_app"#))
    #expect(bodies[1].contains(#""tool_use_id":"t1_1","content":"\#(ToolResult.notRun)","is_error":true"#))
    #expect(!bodies.joined().contains(#""type":"image""#))   // taskScreenshots off
}

@MainActor @Test func malformedRequestsFallBackToTheClassicLoopAndTwoKeepItThere() async {
    let ledger = ConversationLedger()
    // (the conversation's replies, turns sent, classic steps asked, rejections after)
    let table: [([ScriptedClaude.Reply], Int, Int, Int)] = [
        ([.http(400, "tools.0: Extra inputs are not permitted")], 1, 1, 1),
        ([.http(400, "messages.0.content.1.image: image exceeds 5 MB"), .http(400, "prompt is too long")], 2, 1, 1),
        ([.http(400, "invalid_request_error")], 1, 1, 2),
        ([.calls([done])], 0, 1, 2),           // two this session: the conversation is not tried
    ]
    for (i, (replies, turns, classic, rejections)) in table.enumerated() {
        let claude = ScriptedClaude(replies)
        let input = FakeInput()
        #expect(await runner(claude, input: input, ledger: ledger).run(goal: "type it", mode: .command) == .done("typed"), "row \(i)")
        let (sent, asked) = (await claude.bodies.count, await claude.resolved)
        #expect(sent == turns && asked == classic && ledger.rejections == rejections, "row \(i)")
        #expect(input.calls.filter { $0.hasPrefix("type:") } == ["type:classic"], "row \(i)")
    }
}

@MainActor @Test func stopDuringAStreamEndsTheTaskStopped() async {
    let claude = ScriptedClaude([.hang])
    let r = runner(claude, input: FakeInput())
    let task = Task { await r.run(goal: "type alpha", mode: .command) }
    try? await Task.sleep(for: .milliseconds(100))
    r.cancel()
    let deadline = Task { try? await Task.sleep(for: .seconds(5)); task.cancel() }   // fails instead of hanging
    #expect(await task.value == .stopped)
    deadline.cancel()
}

@MainActor @Test func aConfirmTurnThatDoesNotConfirmRunsItsActionsAndPastTheCapRunsNothing() async {
    let typeC = (name: "act", input: #"{"kind":"type_text","text":"gamma"}"#)
    let ask = (name: "ask_user", input: #"{"question":"Which one?"}"#)
    let textOnly = ScriptedClaude.Reply.raw([#"data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"Hmm."}}"#,
                                             #"data: {"type":"content_block_stop","index":0}"#,
                                             #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#, #"data: {"type":"message_stop"}"#])
    // (step cap, the replies after the claim, what was typed, outcome)
    let table: [(Int, [ScriptedClaude.Reply], [String], TaskOutcome)] = [
        (5, [.calls([typeC, done]), .calls([done])], ["type:alpha", "type:gamma"], .done("Typed both")),   // a different action runs
        (1, [.calls([typeC, done])], ["type:alpha"], .stuck(TaskRunner.stepLimit)),        // past the cap nothing new runs
        (1, [.calls([ask])], ["type:alpha"], .stuck(TaskRunner.stepLimit)),                // ...and nothing is asked
        (5, [textOnly, .calls([typeA, done])], ["type:alpha"], .done("Typed both")),       // a bad reply keeps the claim
    ]
    for (cap, after, typed, outcome) in table {
        let claude = ScriptedClaude([.calls([typeA, done])] + after)
        let input = FakeInput()
        #expect(await runner(claude, input: input, confirmDone: true, maxSteps: cap).run(goal: "type alpha", mode: .command) == outcome)
        #expect(input.calls.filter { $0.hasPrefix("type:") } == typed, "cap \(cap)")
    }
}

@MainActor @Test func pointClicksNeedAPictureAndAnEmptyReplyIsNotKept() async {
    let point = (name: "act", input: #"{"kind":"click","target_kind":"point","x":10,"y":10}"#)
    let empty = [#"data: {"type":"message_start","message":{"usage":{"input_tokens":5}}}"#,
                 #"data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
                 #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" "}}"#,
                 #"data: {"type":"content_block_stop","index":0}"#,
                 #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":1}}"#,
                 #"data: {"type":"message_stop"}"#]
    let claude = ScriptedClaude([.raw(empty), .calls([point, typeA]), .calls([done])])
    let input = FakeInput()
    #expect(await runner(claude, input: input, shots: nil).run(goal: "type alpha", mode: .command) == .done("Typed both"))
    let bodies = await claude.bodies
    // The empty reply went nowhere: the first turn went again as it was, with no assistant turn before it.
    #expect(bodies.count == 3 && bodies[1] == bodies[0] && !bodies[1].contains(#""role":"assistant""#))
    #expect(input.calls.isEmpty || !input.calls.contains { $0.hasPrefix("type:") || $0.hasPrefix("click") })
    #expect(bodies[2].contains(ScreenshotGeometry.needsPictureReason))
}

@MainActor @Test func aDeclinedAttemptsHeldActsNeverRunInAConfirmTurn() async {
    // The confirm turn: the declined attempt repeats the claimed act (released by the text after it), then the
    // fallback model repeats it with done. Only the fallback model's calls count: they confirm, nothing runs again.
    let sse = ScriptedClaude.sse([typeA, done], turn: 2, stop: "tool_use")
    let declined = [sse[0], sse[1].replacingOccurrences(of: "t2_0", with: "x"), sse[2], sse[3], sse[4],
                    #"data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":"ok"}}"#,
                    #"data: {"type":"content_block_stop","index":1}"#,
                    #"data: {"type":"content_block_start","index":2,"content_block":{"type":"fallback","from":{"model":"a"},"to":{"model":"b"}}}"#,
                    #"data: {"type":"content_block_stop","index":2}"#]
    let fallback = sse.dropFirst().map { $0.replacingOccurrences(of: #""index":0"#, with: #""index":3"#)
                                          .replacingOccurrences(of: #""index":1"#, with: #""index":4"#) }
    let claude = ScriptedClaude([.calls([typeA, done]), .raw(declined + fallback), .calls([done])])
    let input = FakeInput()
    #expect(await runner(claude, input: input, confirmDone: true).run(goal: "type alpha", mode: .command) == .done("Typed both"))
    #expect(input.calls.filter { $0.hasPrefix("type:") } == ["type:alpha"])
    #expect((await claude.bodies).count == 2)
}

@MainActor @Test func aRouteThatMissesHandsTheConversationItsHistory() async {
    let store = FakeRouteStore()
    let missing = CompiledStep(intent: "press Gone", actions: [RouteAction(.click, target: RouteTarget(role: "AXButton", title: "Gone"))],
                               check: RouteCheck(kind: .mediaPlaying))
    store.routes = [Route(goal: "type alpha", host: nil, steps: [], savedAt: Date(),
                          compiled: CompiledRoute(pattern: ["type", "alpha"], slots: 0, start: RouteStart(app: "Safari"),
                                                  steps: [missing, missing], done: "typed"))]
    let claude = ScriptedClaude([.calls([done])])
    #expect(await runner(claude, input: FakeInput(), routes: store).run(goal: "type alpha", mode: .command) == .done("Typed both"))
    let first = await claude.bodies.first ?? ""
    #expect(first.contains("History:") && first.contains("route step 1 found no unique target") && first.contains("Step: 1 of 12"))
}

@MainActor @Test func aReturnAfterAnOpenedAddressInTheSameTurnDoesNotRun() async {
    let address = (name: "act", input: #"{"kind":"type_text","text":"example.com"}"#)
    let enter = (name: "act", input: #"{"kind":"press_key","key":"return"}"#)
    let claude = ScriptedClaude([.calls([address, enter, typeA]), .calls([done])])
    let input = FakeInput(), ax = FakeElements()
    #expect(await runner(claude, input: input, ax: ax).run(goal: "go to example.com", mode: .command) == .done("Typed both"))
    #expect(ax.opened.map(\.url.absoluteString) == ["https://example.com"])
    // The second call did not run, and the turn went on: the third did.
    #expect(input.chords.isEmpty && input.calls.filter { $0.hasPrefix("type:") } == ["type:alpha"])
    #expect((await claude.bodies)[1].contains(#""tool_use_id":"t1_1","content":"\#(TaskRunner.droppedReturn)"},"#))
}

@MainActor @Test func aPointClickOnAWindowsCloseButtonNeedsARequestToClose() async {
    let point = (name: "act", input: #"{"kind":"click","target_kind":"point","x":10,"y":10}"#)
    // (goal, what was clicked)
    let table: [(String, [String])] = [("type alpha", []), ("close this window", ["click:120,120"])]
    for (goal, clicked) in table {
        let claude = ScriptedClaude([.calls([point]), .calls([done])])
        let input = FakeInput(), ax = FakeElements()
        ax.hits = [.element(HitElement(role: "AXButton", subrole: "AXCloseButton"))]
        #expect(await runner(claude, input: input, ax: ax).run(goal: goal, mode: .command) == .done("Typed both"), "\(goal)")
        #expect(input.calls.filter { $0.hasPrefix("click") } == clicked, "\(goal)")
        #expect((await claude.bodies)[1].contains("blocked: the click lands on a window's close button") == clicked.isEmpty, "\(goal)")
    }
}

/// Waits (up to 5 s) until `ready` holds.
@MainActor private func until(_ ready: @MainActor () async -> Bool) async {
    for _ in 0..<500 where !(await ready()) { try? await Task.sleep(for: .milliseconds(10)) }
}

@MainActor @Test func wordsSaidWhileATaskRunsReachItsNextTurnAndItsGuards() async {
    let point = (name: "act", input: #"{"kind":"click","target_kind":"point","x":10,"y":10}"#)
    // (words said during step two, cut it off, what was clicked); step two's reply comes only after the words.
    let table: [(String?, Bool, [String])] = [
        (nil, false, []),
        // A correction at step two changes step three: the guard reads the request with the user's words.
        ("close this window", false, ["click:120,120"]),
        // A negation cuts off step two's reply, which never comes; it is asked again with the words, and nothing of it ran.
        ("No, close this window.", true, ["click:120,120"]),
    ]
    for (words, cut, clicked) in table {
        let gate = TestGate()
        let claude = ScriptedClaude([.calls([typeA]), cut ? .hang : .held([typeA], gate), .calls([point]), .calls([done])])
        let input = FakeInput(), ax = FakeElements()
        ax.hits = [.element(HitElement(role: "AXButton", subrole: "AXCloseButton"))]
        let r = runner(claude, input: input, ax: ax)
        let task = Task { await r.run(goal: "type alpha", mode: .command) }
        await until { await claude.bodies.count == 2 }
        if let words { #expect(r.acceptsSteering); r.steer(words, cancelStep: cut) }
        gate.open()
        #expect(await task.value == .done("Typed both"), "\(words ?? "-")")
        let bodies = await claude.bodies
        #expect(input.calls.filter { $0.hasPrefix("click") } == clicked, "\(words ?? "-")")
        #expect(input.calls.filter { $0.hasPrefix("type:") }.count == (cut ? 1 : 2), "\(words ?? "-")")
        #expect(!bodies[1].contains("The user said while you worked"))
        #expect(bodies[2].contains("The user said while you worked") == (words != nil), "\(words ?? "-")")
    }
}

private struct NoASR: Transcribing { func transcribe(_ samples: [Float]) async throws -> String { "" } }

@MainActor @Test func wordsATaskEndedBeforeSendingRunAfterItUnlessStopped() async {
    let typeC = (name: "act", input: #"{"kind":"type_text","text":"gamma"}"#)
    // (a stop after the added words, what was typed, turns sent)
    let table: [(Bool, [String], Int)] = [(false, ["type:alpha", "type:gamma"], 4), (true, ["type:alpha"], 2)]
    for (stop, typed, turns) in table {
        // The reply in flight when the words come ends the task; they then run as the next request.
        let gate = TestGate()
        let claude = ScriptedClaude([.calls([typeA]), .held([done], gate), .calls([typeC]), .calls([done])])
        let input = FakeInput(), ax = FakeElements(), overlay = FakeOverlay()
        ax.front = "Safari"
        var config = AppConfig()
        config.intentBackend = .claude
        config.anthropicAPIKey = "test-key"
        config.confirmDone = false
        let executor = ActionExecutor(input: input, ax: ax, overlay: overlay, config: config, frontTimeout: .milliseconds(100))
        let observer = ScreenObserver(ax: ax, maxElements: config.maxObservedElements)
        let r = TaskRunner(config: config, resolver: claude, executor: executor, observer: observer, overlay: overlay,
                           sleep: { _ in }, screenshots: FakeScreenshots())
        let p = VoicePipeline(config: config, transcriber: NoASR(), resolver: claude, executor: executor, overlay: overlay,
                              ax: ax, observer: observer, taskRunner: r)
        await p.handle(transcript: "fill the form with the first word", trace: LatencyTrace())
        await until { await claude.bodies.count == 2 }
        await p.handle(transcript: "also add gamma at the end", trace: LatencyTrace())
        #expect(overlay.reports.contains { $0.status == .done(TaskRunner.addedToTask) }, "\(stop)")
        if stop { await p.handle(transcript: "stop", trace: LatencyTrace()) }
        gate.open()
        await p.waitForTask()
        #expect(input.calls.filter { $0.hasPrefix("type:") } == typed, "\(stop)")
        let bodies = await claude.bodies
        #expect(bodies.count == turns && (turns < 3 || bodies[2].contains("also add gamma at the end")), "\(stop)")
    }
}

@MainActor @Test func aTakeoverPausesTheTaskAndContinueResumesItOnAFreshScreen() async {
    // (what the user says while it is paused, outcome, turns sent)
    let table: [(String, TaskOutcome, Int)] = [
        ("continue", .done("Typed both"), 3),
        ("open the mail app", .stopped, 2),
    ]
    for (said, outcome, turns) in table {
        let claude = ScriptedClaude([.calls([typeA]), .hang, .calls([done])])
        let ax = FakeElements()
        // The 60 s pause timeout must not fire here; other waits pass at once.
        let r = runner(claude, input: FakeInput(), ax: ax, sleep: { d in
            if d >= .seconds(30) { try? await Task.sleep(for: .seconds(3600)) }
        })
        let task = Task { await r.run(goal: "type alpha", mode: .command) }
        await until { await claude.bodies.count == 2 }
        #expect(r.takeOver(), "\(said)")
        await until { r.awaitedAnswer == .resume }
        ax.elements = [UIElementInfo(id: 1, frame: CGRect(x: 100, y: 40, width: 80, height: 30), title: "Freshly moved", role: "AXButton")]
        r.answer(said)
        #expect(await task.value == outcome, "\(said)")
        let bodies = await claude.bodies
        #expect(bodies.count == turns, "\(said)")
        if turns == 3 { #expect(bodies[2].contains(ConversationTurns.resumed) && bodies[2].contains("Freshly moved")) }
    }
    // A takeover while no reply streams (here: right after "continue", before the re-read) pauses before the next turn.
    let claude = ScriptedClaude([.calls([typeA]), .hang, .calls([done])])
    let r = runner(claude, input: FakeInput(), sleep: { d in if d >= .seconds(30) { try? await Task.sleep(for: .seconds(3600)) } })
    let task = Task { await r.run(goal: "type alpha", mode: .command) }
    await until { await claude.bodies.count == 2 }
    #expect(r.takeOver())
    await until { r.awaitedAnswer == .resume }
    r.answer("continue")
    #expect(r.takeOver())
    await until { r.awaitedAnswer == .resume }
    #expect((await claude.bodies).count == 2)   // nothing was sent while the user had the mouse
    r.answer("continue")
    #expect(await task.value == .done("Typed both"))
}

@MainActor @Test func aTakeoverStopsAnActionThatRunsOutsideAStreamedReply() async {
    // A confirm turn's held acts run after its reply ended: a takeover while one types still stops the typing.
    let long = String(repeating: "b", count: 130)   // three pieces of typing
    let typeLong = (name: "act", input: #"{"kind":"type_text","text":"\#(long)"}"#)
    let claude = ScriptedClaude([.calls([typeA, done]), .calls([typeLong, done]), .calls([done])])
    let input = FakeInput(), ax = FakeElements()
    let r = runner(claude, input: input, confirmDone: true, ax: ax, sleep: { d in if d >= .seconds(30) { try? await Task.sleep(for: .seconds(3600)) } })
    ax.onFocusRead = { if input.calls.contains(where: { $0.hasPrefix("type:b") }) { MainActor.assumeIsolated { _ = r.takeOver() } } }
    let task = Task { await r.run(goal: "type alpha", mode: .command) }
    await until { r.awaitedAnswer == .resume }
    #expect(input.calls.filter { $0.hasPrefix("type:b") }.count < 3)   // the rest was never typed
    r.answer("open the mail app")
    #expect(await task.value == .stopped)
}

/// A question ends with the `answer` tool (plan C6): the whole answer goes on the panel, past the 200 characters the
/// other texts keep, and nothing runs.
@MainActor @Test func anAnswerEndsTheTaskOnThePanelAndRunsNothing() async {
    let text = "Emily said Friday works for dinner at 7. " + String(repeating: "She can't do Saturday. ", count: 10)
    let answer = (name: "answer", input: #"{"text":"\#(text)"}"#)
    let claude = ScriptedClaude([.calls([answer])])
    let input = FakeInput()
    let r = runner(claude, input: input)
    #expect(await r.run(goal: "what did emily say about friday", mode: .command) == .done(AnswerPanelContent.rowLine))
    #expect((r.overlay as? FakeOverlay)?.answers.map(\.text) == [text.trimmingCharacters(in: .whitespaces)])
    let turns = await claude.bodies.count
    #expect(input.calls.filter { !$0.hasPrefix("release") }.isEmpty && turns == 1)
}

/// Stands in for the ScreenCaptureKit stream: on start it stores one frame, as a running stream would.
@MainActor private final class FakeLiveCapture: LiveFrameCapturing {
    let store = LiveFrameStore<LivePixels>()
    private(set) var isRunning = false
    private(set) var display: UInt32?
    private(set) var starts = 0, stops = 0
    func start(display: UInt32?) async -> Bool {
        if isRunning, display == self.display { return true }
        starts += 1
        isRunning = true
        self.display = display ?? 1
        store.open()
        show(at: 1.05, on: self.display)
        return true
    }

    /// A 192 by 96 frame of a dark screen, with a light card at the top left when `card`, as the stream delivers it.
    nonisolated static func frame(display: UInt32, at: Double, card: Bool) -> (LiveViewFrame, LumaThumb) {
        var luma = [UInt8](repeating: 30, count: 192 * 96)
        if card { for y in 0..<48 { for x in 0..<96 { luma[y * 192 + x] = 220 } } }
        let frame = LiveViewFrame(display: display, at: at, width: 192, height: 96, bytes: luma.count * 3 / 2,
                                  pixels: LivePixels(luma: Data(luma), chroma: Data(repeating: 128, count: luma.count / 2)))
        return (frame, LumaThumb(width: 192, height: 96, luma: Data(luma)))
    }

    /// Delivers one frame at host time `at`, vouched for by a clear guard sample just before it.
    nonisolated func show(at: Double, card: Bool = false, on display: UInt32? = nil) {
        store.observe(FrameGuardSample(at: at - 0.01, secureInput: false, passwordFocus: false))
        let (frame, thumb) = Self.frame(display: display ?? 1, at: at, card: card)
        store.offer(frame, thumb: thumb)
    }
    func stop() {
        if isRunning { stops += 1 }
        isRunning = false
        store.close()
    }
}

/// The stream runs only for a task of the agent harness, and after the task no frame is kept, even one delivered late.
@MainActor @Test func liveViewRunsForTheAgentHarnessTaskAndKeepsNothingAfterIt() async {
    for agent in [false, true] {
        let claude = ScriptedClaude([.calls([typeA]), .calls([done])])
        let r = runner(claude, input: FakeInput(), harness: agent ? .agent : .classic)
        let live = FakeLiveCapture()
        r.liveView = live
        #expect(await r.run(goal: "type alpha", mode: .command) == .done("Typed both"))
        #expect(live.starts == (agent ? 1 : 0) && live.stops == (agent ? 1 : 0), "agent \(agent)")
        #expect(live.store.isEmpty && !live.store.isOpen)
        let late = LiveViewFrame(display: 1, at: 2, width: 2, height: 2, bytes: 6, pixels: LivePixels(luma: Data(), chroma: Data()))
        #expect(live.store.offer(late) == nil && live.store.isEmpty)
    }
    // A stop (or a takeover) ends the stream at once.
    let r = runner(ScriptedClaude([]), input: FakeInput(), harness: .agent)
    let live = FakeLiveCapture()
    r.liveView = live
    await r.startLiveView()
    #expect(live.isRunning && !live.store.isEmpty)
    r.cancel()
    #expect(!live.isRunning && live.store.isEmpty)
}

/// The agent harness's typed tools (plan A2): a batch runs in order through the same guards, stops at the first refusal
/// with the rest `not run`, and a call that does not fit its tool is answered with its reason and runs nothing.
@MainActor @Test func theAgentsTypedCallsRunInOrderStopAtTheFirstRefusalAndAMisfitIsAnswered() async {
    func call(_ name: String, _ input: String) -> (name: String, input: String) { (name, input) }
    let claude = ScriptedClaude([
        .calls([call("type_text", #"{"text":"alpha"}"#), call("press_key", #"{"key":"q","modifiers":["command"]}"#),
                call("type_text", #"{"text":"beta"}"#)]),
        .calls([call("click", "{}"), call("type_text", #"{"text":"gamma"}"#)]),
        .calls([done]),
    ])
    let input = FakeInput()
    let r = runner(claude, input: input, shots: nil)
    r.agent = AgentSettings()
    #expect(await r.run(goal: "type alpha", mode: .command) == .done("Typed both"))
    let bodies = await claude.bodies
    #expect(input.calls.filter { $0.hasPrefix("type:") } == ["type:alpha"])
    #expect(bodies[0].contains(#""name":"type_text""#) && !bodies[0].contains(#""name":"act""#))
    #expect(bodies[1].contains(#""tool_use_id":"t1_0","content":"ok"#))
    #expect(bodies[1].contains(#""tool_use_id":"t1_1","content":"FAILED: blocked"#))
    #expect(bodies[1].contains(#""tool_use_id":"t1_2","content":"\#(ToolResult.notRun)","is_error":true"#))
    #expect(bodies[2].contains("click needs number, or x and y") && bodies[2].contains(#""tool_use_id":"t2_1","content":"\#(ToolResult.notRun)""#))
}

/// Plan V6: a computer-tool click is mapped from the turn's picture and runs through the same act path; a second point
/// in the batch is refused and the calls after it get the docs' halt text, each result echoing `toolset_name`.
@MainActor @Test func aComputerToolClickMapsFromTheTurnPictureAndALaterPointIsRefused() async {
    let claude = ScriptedClaude([
        .calls([(name: "computer:left_click", input: #"{"coordinate":[50,25]}"#),
                (name: "computer:double_click", input: #"{"coordinate":[60,25]}"#),
                (name: "computer:mouse_move", input: #"{"coordinate":[1,1]}"#)]),
        .calls([done]),
    ])
    let input = FakeInput()
    _ = await runner(claude, input: input, harness: .agent).run(goal: "click the canvas", mode: .command)
    let bodies = await claude.bodies
    #expect(bodies[0].contains(#"{"type":"computer_toolset_20260801","configs":"#))
    #expect(input.calls.filter { $0.hasPrefix("click") } == ["click:200,150"])
    #expect(bodies[1].contains(#""name":"left_click","toolset_name":"computer","input":{"coordinate":[50,25]}"#))
    #expect(bodies[1].contains(#""tool_use_id":"t1_1","toolset_name":"computer","content":"\#(ScreenshotGeometry.notFirstReason)","is_error":true"#))
    #expect(bodies[1].contains(#""tool_use_id":"t1_2","toolset_name":"computer","content":"\#(PixelTools.haltText)","is_error":true"#))
}

/// Plan V5: the agent harness sends the element list once and then only what changed, and refuses a number that is not
/// on it; the classic loop sends the whole list every turn.
@MainActor @Test func theAgentHarnessSendsTheElementListOnceAndRefusesANumberNotOnIt() async {
    for agent in [false, true] {
        // The agent harness's typed tools (plan A2), the classic loop's act.
        let (type, stray) = agent ? ((name: "type_text", input: #"{"text":"alpha"}"#), (name: "click", input: #"{"number":5}"#))
            : (typeA, (name: "act", input: #"{"kind":"click","target_kind":"label","target_number":5}"#))
        let claude = ScriptedClaude([.calls([type]), .calls([stray]), .calls([done])])
        let input = FakeInput()
        _ = await runner(claude, input: input, harness: agent ? .agent : .classic).run(goal: "type alpha", mode: .command)
        let bodies = await claude.bodies
        #expect(bodies.count == 3 && bodies[0].contains(#"Visible elements:\n  1 [button] Reload"#), "agent \(agent)")
        let second = bodies[1].dropFirst(bodies[0].count - 2)   // what turn 2 appended
        #expect(second.contains("Elements: no change since step 1.") == agent, "agent \(agent)")
        #expect(second.contains("Visible elements:") == !agent, "agent \(agent)")
        #expect(bodies[2].contains("there is no element 5 in the list") == agent, "agent \(agent)")
        #expect(!input.calls.contains { $0.hasPrefix("click") }, "agent \(agent)")
    }
}

/// Plan V3: a card shown and gone while the model thought reaches the next turn as an earlier moment, cropped and
/// labelled as not the current screen; the classic harness sends none.
@MainActor @Test func aCardShownAndGoneBetweenTurnsReachesTheNextTurn() async {
    for agent in [false, true] {
        let live = FakeLiveCapture()
        let type = agent ? (name: "type_text", input: #"{"text":"alpha"}"#) : typeA
        let claude = ScriptedClaude([.calls([type]), .calls([done])], onTurn: { turn in
            guard turn == 1 else { return }
            // While the first reply is on its way: the card comes, stays a moment, and goes.
            let display = live.store.freshest()?.display
            for (i, card) in [true, true, false].enumerated() { live.show(at: 2 + Double(i) / 10, card: card, on: display) }
        })
        let r = runner(claude, input: FakeInput(), harness: agent ? .agent : .classic)
        r.liveView = live
        #expect(await r.run(goal: "type alpha", mode: .command) == .done("Typed both"), "agent \(agent)")
        let bodies = await claude.bodies
        #expect(bodies.count == 2, "agent \(agent)")
        #expect(!bodies[0].contains(EarlierMoment.intro))
        let second = bodies[1].dropFirst(bodies[0].count - 2)
        #expect(second.contains(EarlierMoment.intro) == agent, "agent \(agent)")
        #expect(second.contains("Earlier moment 1: 0.") == agent && !second.contains("Earlier moment 2:"), "agent \(agent)")
        // The card's area, padded to the smallest crop: x 0-120, y 0-80 of the current screenshot's pixels.
        #expect(second.contains("the area x 0-120, y 0-80") == agent, "agent \(agent)")
    }
}

/// Plan V4: on the agent harness a click is checked on the live frames: one that changed nothing where it aimed stops
/// the batch, and the call after it is not run; one that changed it lets the batch go on. The classic loop checks nothing.
@MainActor @Test func aClickThatChangedNothingStopsTheAgentsBatch() async {
    // (harness, the click lights up what it aimed at, typed, what the click's result says)
    let rows: [(AgentHarness, Bool, [String], String)] = [
        (.agent, false, [], ActionCheck.noEffectLine),
        (.agent, true, ["type:alpha"], "ok; confirmed: the screen changed where it aimed"),
        (.classic, false, ["type:alpha"], #""tool_use_id":"t1_0","content":"ok""#),
    ]
    for (harness, lights, typed, result) in rows {
        let calls = harness == .agent ? [(name: "click", input: #"{"number":1}"#), (name: "type_text", input: #"{"text":"alpha"}"#)]
            : [(name: "act", input: #"{"kind":"click","target_kind":"label","target_number":1}"#), typeA]
        let claude = ScriptedClaude([.calls(calls), .calls([done])])
        let input = FakeInput(), live = FakeLiveCapture()
        if lights { input.onClick = { live.show(at: 3, card: true, on: live.store.freshest()?.display) } }
        let r = runner(claude, input: input, harness: harness)
        r.liveView = live
        _ = await r.run(goal: "click reload then type alpha", mode: .command)
        let bodies = await claude.bodies
        #expect(input.calls.filter { $0.hasPrefix("type:") } == typed, "\(harness) \(lights)")
        #expect(bodies.count == 2 && bodies[1].contains(result), "\(harness) \(lights)")
    }
}

/// Plan V4: a sheet that opens while the model thinks, with no action of the agent to explain it, cuts the reply off;
/// the turn is asked again on the fresh screen with a line saying what appeared, and a destructive button on that
/// sheet still waits for a spoken yes: the re-ask goes through the same guards.
@MainActor @Test func aSurpriseCutsTheReplyOffAndTheReaskIsStillGuarded() async {
    let watcher = FakeWatcher()
    let claude = ScriptedClaude([.late([(name: "type_text", input: #"{"text":"alpha"}"#)]),
                                 .calls([(name: "click", input: #"{"number":2}"#)]), .calls([done])],
                                onTurn: { turn in if turn == 1 { watcher.appear(.sheetCreated) } })
    let input = FakeInput(), ax = FakeElements()
    let r = runner(claude, input: input, ax: ax, harness: .agent, watcher: watcher)
    ax.elements += [UIElementInfo(id: 2, frame: CGRect(x: 200, y: 40, width: 80, height: 30), title: "Delete", role: "AXButton")]
    let task = Task { await r.run(goal: "tidy up the downloads folder", mode: .command) }
    await until { r.awaitedAnswer == .confirm }
    let bodies = await claude.bodies
    #expect(bodies.count == 2 && bodies[0].contains("2 [button] Delete"))
    // The cut-off reply ran nothing and is not in the history: the second request is the first one sent again, plus the note.
    #expect(input.calls.filter { $0.hasPrefix("type:") }.isEmpty)
    #expect(bodies[1].contains("While you were thinking, a sheet or dialog opened in 'Safari'."))
    #expect(!bodies[1].contains(#""role":"assistant""#))
    r.answer("no")
    #expect(await task.value == .stopped)
    #expect(!input.calls.contains { $0.hasPrefix("click") })
}

/// Plan U2: a teach walk of three steps. Code advances each one: the step's expect met on the screen, the user's own
/// input and then a changed screen, and "do it for me", which runs the step's do_it through the guards. The walk acts
/// only on that last one.
@MainActor @Test func aTeachWalkAdvancesWhenTheUserActsAndActsOnlyWhenAsked() async {
    let reload = UIElementInfo(id: 1, frame: CGRect(x: 100, y: 40, width: 80, height: 30), title: "Reload", role: "AXButton")
    let settings = UIElementInfo(id: 2, frame: CGRect(x: 200, y: 40, width: 80, height: 30), title: "Settings", role: "AXButton")
    let name = UIElementInfo(id: 3, frame: CGRect(x: 300, y: 40, width: 80, height: 30), title: "Name", role: "AXTextField")
    let claude = ScriptedClaude([
        .calls([("annotate", #"{"shape":"circle","number":1,"label":"Reload"}"#),
                ("show_step", #"{"line":"Click Reload.","expect":{"element":"Settings"}}"#)]),
        .calls([("show_step", #"{"line":"Click in the Name field."}"#)]),
        .calls([("show_step", #"{"line":"Click Reload again.","do_it":{"tool":"click","input":{"number":1}}}"#)]),
        .calls([("done", #"{"summary":"That is how."}"#)]),
    ])
    let input = FakeInput(), ax = FakeElements()
    let r = runner(claude, input: input, ax: ax, harness: .agent,
                   sleep: { d in if d >= .seconds(30) { try? await Task.sleep(for: .seconds(3600)) } })
    let task = Task { await r.run(goal: "teach me how to reload", mode: .command) }
    await until { r.awaitedAnswer == .teach }
    ax.elements = [reload, settings]                       // step 1: the expected screen
    await until { await claude.bodies.count == 2 }
    await until { r.awaitedAnswer == .teach }
    ax.elements = [reload, settings]
    #expect(r.takeOver())                                  // step 2: the user's own click, then a new screen
    ax.elements = [reload, settings, name]
    await until { await claude.bodies.count == 3 }
    await until { r.awaitedAnswer == .teach }
    #expect(!input.calls.contains { $0.hasPrefix("click") })
    r.answer("do it for me")                               // step 3: done for them
    #expect(await task.value == .done("That is how."))
    let bodies = await claude.bodies
    #expect(bodies.count == 4)
    #expect(bodies[0].contains(#""name":"show_step""#) && !bodies[0].contains(#""name":"type_text""#))
    #expect(bodies[1].contains(TaskRunner.teachExpected) && bodies[2].contains(TaskRunner.teachLearner))
    #expect(bodies[3].contains("the user asked you to do this step; ok"))
    #expect(input.calls.filter { $0.hasPrefix("click") }.count == 1)
    #expect(r.teachWalk.state == .done && r.teachWalk.step == 3)
}
