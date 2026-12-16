import Foundation
import CoreGraphics
import NoHandsCore

/// The session's count of requests the API called malformed (NH-206). Two keep every task on the classic loop until
/// relaunch; it outlives a runner, which a backend switch replaces.
@MainActor public final class ConversationLedger {
    public static let shared = ConversationLedger()
    public private(set) var rejections = 0
    public init() {}
    func reject() { rejections += 1 }
}

/// One turn of the conversation as it streams: what ran, what each call got back, and how the turn ends.
@MainActor final class ConversationTurn {
    enum Terminal {
        case done(String, id: String), stuck(String), ask(String, id: String), answer(String, id: String), ignore
        /// A teach step (plan U2): its line is shown and the turn waits for the user.
        case teach(TeachStep, id: String)
    }

    let n: Int
    let labels: [Int: UIElementInfo]
    let observation: ScreenObservation
    /// Cleared when the API refused it, so a point click is not mapped against a picture the model never saw.
    var picture: VisionInput?
    /// The turn after a claimed `done`: act calls wait for the end of the reply (`runConversation`).
    let holding: Bool
    let started: ContinuousClock.Instant

    var order: [String] = []
    var results: [String: ToolResult] = [:]
    var held: [(id: String, actions: [Action], expect: ExpectedOutcome?)] = []
    var ran: [Action] = []
    var targets: [Int: TargetName] = [:]
    var failure: String?
    var terminal: Terminal?
    /// The batch is over: later calls are answered "not run".
    var stopped = false
    /// An act call reached the guards: the turn can no longer be asked again.
    var acted = false
    var actCalls = 0
    /// The typed-address guard's state across the turn's calls, as across a classic step's actions (NH-217).
    var addresses = TypedAddressGuard.Batch()
    /// The agent harness's element list for this turn (plan V5); nil on the classic loop.
    var listing: ElementListing?
    var valid = 0
    var actMs = 0
    var checkMs = 0
    var firstActionMs: Int?
    var readings: [String] = []
    /// The agent harness (plan A2): what a call read goes back in its own result, so no `Read:` lines on the next screen.
    var readsInResults = false
    /// The readings the next screen shows: none when they went back in the results.
    var screenReadings: [String] { readsInResults ? [] : readings }
    var found: UIElementInfo?
    /// The marks this turn's `annotate` calls put up (plan U2); cleared when the step ends.
    var marks: [ScreenMark] = []
    var ended: (outcome: TaskOutcome, hud: String?)?
    var begun = false

    init(n: Int, labels: [Int: UIElementInfo], observation: ScreenObservation, picture: VisionInput?, holding: Bool,
         started: ContinuousClock.Instant) {
        self.n = n; self.labels = labels; self.observation = observation; self.picture = picture; self.holding = holding
        self.started = started
    }

    /// The API declined the reply so far and another model goes on (`StreamEvent.switched`): held acts never run,
    /// and a `done`, question or stop the declined attempt made no longer decides the turn. Acts that already ran
    /// and their failures stand.
    func switchModels() {
        for h in held { answer(h.id, "not run: the reply switched models", error: true) }
        held = []
        terminal = nil
        stopped = failure != nil || ended != nil
        // Only the new model's calls make the reply usable; acts that already ran keep it a step.
        if !acted { valid = 0 }
    }

    func answer(_ id: String, _ text: String, error: Bool = false, data: [CallData] = []) {
        results[id] = ToolResult(id: id, text: text, isError: error, data: data)
    }

    /// The first failure stops the batch.
    func fail(_ id: String, _ text: String) {
        answer(id, text, error: true)
        failure = failure ?? text
        stopped = true
    }

    /// Every call's result, in call order; a call never answered (the stream broke) is not run.
    func toolResults(calls: [ToolCall]) -> [ToolResult] {
        calls.map { (results[$0.id] ?? ToolResult(id: $0.id, text: ToolResult.notRun, isError: true)).answering($0) }
    }
}

extension TaskRunner {
    enum ConversationEnd { case ended(TaskOutcome), fallBack(steps: Int, screen: Observed) }

    /// A `done` that came with actions, waiting for the next turn to confirm it (NH-194).
    struct Claim { var intent: String; var actions: [Action]; var labels: [Int: UIElementInfo]; var readings: [String] }

    /// The user turn being sent: rebuilt without its picture when the API refuses it.
    struct PendingTurn {
        var request: StepRequest
        var results: [ToolResult]?
        var note: String?
        /// The agent harness's element text (plan V5) in place of the classic list; nil on the classic loop.
        var elements: String?
        /// The agent harness's date line on the first turn (plan A2); nil on the classic loop and on results turns.
        var today: String?
        /// The agent harness's earlier moments (plan V3), sent with a results turn; empty on the classic loop.
        var moments: [EarlierMoment] = []
        var content: [OrderedJSON] {
            results.map { ConversationTurns.results($0, request: request, note: note, elements: elements, moments: moments) }
                ?? ConversationTurns.first(request, note: note, elements: elements, today: today)
        }
        var hasPicture: Bool { if case .image? = request.vision { true } else { false } }
    }

    /// `interrupted`: the reply was cut off on purpose (a correction that starts with a negation, a takeover).
    private enum Streamed { case reply(TurnEnd, ms: Int), end(TaskOutcome, hud: String?), fallBack, interrupted }

    /// Runs the task as one conversation with tools (NH-206). Each turn's tool calls run as they arrive, through the
    /// same guards as the classic loop (`act`); each turn ends with one result per call and the fresh screen. A request
    /// the API calls malformed, or a stream that breaks after an action ran, hands the task back with the steps used
    /// and the current screen. `startStep` is the steps a replayed route already used (NH-213); its first turn
    /// carries the History so far.
    func runConversation(_ transport: any ConversationTransport, goal: String, mode: Mode, earlier: EarlierTask?,
                         maxSteps: Int, playbackGoal: String, observation first: ScreenObservation,
                         labels firstLabels: [Int: UIElementInfo], settled firstSettle: Duration,
                         startStep: Int = 0, teach: Bool = false) async -> ConversationEnd {
        inConversation = true
        (surprise, surprisesInARow, surprisesInTask, lastActionEndMs) = (nil, 0, 0, nil)
        // The agent harness (plan A2): what a call read goes back in its result, and a person named in a skill call is
        // resolved in code from the user's words. The classic loop keeps neither.
        if agent != nil {
            executor.collectsCallData = true
            executor.resolveRecipient = { [weak self] call, said in
                await self?.resolveRecipient(call, said: said) ?? .failure(ActionFailure(ActionExecutor.cancelled))
            }
        }
        _ = executor.takeCallData()
        defer {
            inConversation = false; streaming = false; stopLiveView(); turnNumbering = nil
            annotator?.hideMarks()   // a teach walk's marks never outlive the task, however it ended
            executor.collectsCallData = false; executor.resolveRecipient = nil; _ = executor.takeCallData()
        }
        await startLiveView()
        // The guards read the goal plus the words the user added while the task ran (NH-227).
        var goal = goal
        var observation = first, labels = firstLabels, settled = firstSettle
        let builder = conversationBuilder(harness: taskHarness, teach: teach)
        teachWalk = TeachWalk()
        defer { teachWalk.apply(.finish) }
        // The agent harness's token cap (plan A3); the classic loop has none.
        var spend = agent?.taskSpend
        // The agent harness sends the element list as a diff with stable numbers (plan V5); the classic loop, nil,
        // sends the whole list every turn.
        var ledger: ElementLedger? = agent == nil ? nil : ElementLedger()
        var listing: ElementListing?
        var convo = Conversation()
        // Early start's picture, when the first screen is the one it photographed.
        var picture = startStep == 0 ? earlyPicture : nil
        earlyPicture = nil
        if picture == nil { picture = await conversationPicture(observation) }
        if isCancelled { return .ended(await finish(.stopped)) }
        var firstRequest = StepRequest(goal: goal, step: startStep + 1, maxSteps: maxSteps, history: history, observation: observation,
                                       vision: picture, earlier: earlier, pastRoute: lastMatched, recent: runRecent, misread: runMisread)
        firstRequest.memory = runMemory
        var pending = PendingTurn(request: firstRequest)
        if agent != nil { let (date, zone) = today(); pending.today = AgentClock.line(date, zone: zone) }
        var repeats = RepeatDetector(limit: 3)
        var badReplies = 0
        var askedAgainForMedia = false
        var claimed: Claim?
        var n = startStep
        /// Notes for the next turn (a cut-off reply, a resume), and whether its screen must be read again first.
        var notes: [String] = []
        var refresh = false
        while true {
            n += 1
            // A `done` claimed on the last step still gets its one confirm turn.
            if n > maxSteps && claimed == nil { return .ended(await finish(.stuck(Self.stepLimit))) }
            if isCancelled { return .ended(await finish(.stopped)) }
            // The cap is checked before each request; the one that crossed it was let finish.
            if let spend, spend.reached {
                PipelineLog.info("task: token cap \(spend.cap) reached at \(Int(spend.tokens)) before turn \(n)")
                return .ended(await finish(.failed(spend.stopLine)))
            }
            // Today's spend cap (plan H2), checked at the same point: before the first request too.
            if let line = dailyCapLine() {
                PipelineLog.info("task: daily cap reached before turn \(n)")
                return .ended(await finish(.failed(line)))
            }
            // The turn boundary (NH-227): a takeover pauses here; the user's words go into the turn about to be sent. A
            // takeover during the re-read pauses again before the turn streams (nothing between here and the stream
            // waits).
            while pauseRequested || refresh {
                if pauseRequested {
                    pauseRequested = false
                    guard await waitToResume(n: n) else {
                        return .ended(await finish(.stopped, hud: isCancelled ? nil : UserTakeover.tookOver))
                    }
                    if !notes.contains(ConversationTurns.resumed) { notes.append(ConversationTurns.resumed) }
                    await startLiveView()
                    refresh = true
                    continue
                }
                refresh = false
                let start = beginSettle()
                var fresh = await observeTimed(mode: mode).result
                if isCancelled { return .ended(await finish(.stopped)) }
                await annotateTabs(&fresh.observation)
                (observation, labels) = fresh
                settled = start.duration(to: .now)
                lastSeen = observation
                picture = await conversationPicture(observation)
                if isCancelled { return .ended(await finish(.stopped)) }
                pending.request.observation = observation
                pending.request.vision = picture
            }
            var said: String?
            if !steered.isEmpty {
                let words = steered
                steered = []
                goal = ([goal] + words).joined(separator: ". ")   // each its own clause for the guards' negation rule
                said = ConversationTurns.userWords(words)
                onStatus?(.running("step \(n) · \(Self.heardCorrection)"))
            }
            if said != nil || !notes.isEmpty {
                // The user's newest words first, so the note limit never cuts them.
                pending.note = ([said, pending.note].compactMap { $0 } + notes).joined(separator: "\n")
                notes = []
            }
            if let current = ledger {
                // Numbered against what the model was last sent; committed below only once the turn is accepted.
                let observer = self.observer, seen = observation
                let focus = await Task.detached { observer.focusRead(observation: seen) }.value
                let l = current.listing(observation, labels: labels, step: n, focus: focus)
                (observation, labels) = (l.observation, l.labels)
                pending.request.observation = observation
                pending.elements = l.text
                listing = l
                turnNumbering = { l.numbering($0, labels: $1) }
            }
            // Earlier moments (plan V3) go with a results turn; a first turn has no earlier turn to compare with. A turn
            // sent again (cut off, refused) keeps the ones it had.
            let moments = takeTurnMoments()
            if pending.results != nil { pending.moments = Array((pending.moments + moments).suffix(Keyframes.sent)) }
            let observeMs = observedMs
            setPhase(.thinking)
            let confirming = claimed
            claimed = nil
            let turn = ConversationTurn(n: n, labels: labels, observation: observation, picture: picture,
                                        holding: confirming != nil, started: now())
            turn.listing = listing
            turn.readsInResults = agent != nil
            let reply: TurnEnd
            let modelMs: Int
            switch await streamTurn(transport, builder: builder, convo: &convo, pending: &pending, turn: turn, goal: goal, mode: mode) {
            case .end(let outcome, let hud): return .ended(await finish(outcome, hud: hud))
            case .fallBack:
                inConversation = false   // the classic loop never pauses: a takeover from here on stops the task
                if pauseRequested { return .ended(await finish(.stopped, hud: UserTakeover.tookOver)) }
                return await handBack(turn, n: n, goal: goal, mode: mode, names: labels)
            case .interrupted:
                // Nothing of the cut-off reply is kept; the next turn says which of its calls ran, on a fresh screen.
                // A surprise (plan V4) also says what appeared.
                interrupting = false
                let surprised = surprise
                surprise = nil
                claimed = confirming
                refresh = true
                if let surprised, !turn.acted { notes.append(Surprise.note(surprised, ran: [])) }
                if turn.acted {
                    let cutOff = surprised == nil ? Self.cutOffByUser : Self.cutOffBySurprise
                    let failure = turn.failure == ActionExecutor.cancelled ? cutOff : turn.failure ?? cutOff
                    record(StepRecord(intent: ActionSummary.described(turn.ran, targets: turn.targets), actions: turn.ran,
                                      failure: failure, targets: turn.targets), names: routes == nil ? [:] : labels.mapValues(\.title))
                    stepsRun = n
                    if turn.begun { trail.end(number: n, failure: failure); onTrail?(trail) }
                    notes.append(surprised.map { Surprise.note($0, ran: Self.ranLines(turn)) } ?? Self.cutOffNote(turn))
                    // A results turn takes the next step number; the first turn stays step 1 (it carries the request).
                    if pending.results != nil { pending.request.step = n + 1 }
                } else {
                    n -= 1
                }
                continue
            case .reply(let end, let ms):
                reply = end
                surprisesInARow = 0
                picture = pending.request.vision   // without the picture when the API refused it
                modelMs = max(0, ms - turn.actMs - turn.checkMs)
            }
            await transport.record(reply.usage)
            spend?.add(reply.usage)
            PipelineLog.info("claude: turn \(n) \(modelMs + turn.actMs + turn.checkMs)ms first-action=\(turn.firstActionMs.map { "\($0)ms" } ?? "-") "
                             + ClaudeUsage.logFragment(reply.usage))
            if reply.stopReason == "refusal" {
                return .ended(await finish(.failed(PipelineText.hud(for: IntentError.decode(.refusal)) ?? "error")))
            }
            for call in reply.held { turn.answer(call.id, "not run: the reply was cut off at the token limit", error: true) }

            // The turn after a claimed `done`: act calls that repeat the claimed ones on the same targets confirm it
            // and do not run a second time (they may have sent a message); any other act calls run now, in order.
            var confirms = false
            var heldSkipped = false   // a takeover kept the held acts from running: the done or question after them does not stand
            if let confirming {
                let held = turn.held.flatMap(\.actions)
                let acts = keepsSlipFixes ? TypedAddressGuard.rewrite(held, goal: goal) : held
                if case .done? = turn.terminal, !acts.isEmpty, acts == confirming.actions,
                   Self.sameLabels(acts, old: confirming.labels, fresh: labels, overlay: overlay.state) {
                    for h in turn.held { turn.answer(h.id, "not run again: it already ran on the step that said done") }
                    confirms = true
                } else if n > maxSteps, !(turn.held.isEmpty && Self.isDone(turn.terminal)) {
                    // The confirm turn past the cap: only a confirmation (the same acts and done, or done alone)
                    // stands; nothing new runs and no question is asked.
                    return .ended(await finish(.stuck(Self.stepLimit)))
                } else {
                    // Not a confirmation: the held acts run now as an ordinary step. The call that ended the reply
                    // (`done`, a question) came after them and does not stop them; a failure in the reply does.
                    for h in turn.held {
                        if turn.failure != nil || turn.ended != nil || pauseRequested {
                            heldSkipped = heldSkipped || pauseRequested
                            turn.answer(h.id, ToolResult.notRun, error: true); continue
                        }
                        await runAct(h.id, h.actions, h.expect, turn: turn, goal: goal, mode: mode)
                    }
                }
            }
            if let ended = turn.ended { return .ended(await finish(ended.outcome, hud: ended.hud)) }
            if isCancelled { return .ended(await finish(.stopped)) }
            // A held act that failed: the `done` or question after it does not stand.
            if turn.failure != nil || heldSkipped {
                switch turn.terminal {
                case .done(_, let id)?, .ask(_, let id)?, .answer(_, let id)?, .teach(_, let id)?:
                    turn.answer(id, ToolResult.notRun, error: true); turn.terminal = nil
                default: break
                }
            }

            let intent = Self.clipped(reply.text.isEmpty ? ActionSummary.described(turn.ran, targets: turn.targets) : reply.text,
                                      to: Self.questionLimit)
            let names = routes == nil ? [:] : labels.mapValues(\.title)
            // A reply with no usable call is a bad reply (NH-194): nothing ran; two in a row end the task.
            if turn.valid == 0 {
                // Asked again on the same terms: a claimed `done` still waits for its confirmation.
                claimed = confirming
                badReplies += 1
                if badReplies >= Self.maxBadReplies { return .ended(await finish(.failed(PipelineText.didntCatch))) }
                if n >= maxSteps { return .ended(await finish(.stuck(Self.stepLimit))) }
                let why = turn.failure ?? Self.badReply + "no tool call"
                PipelineLog.info("task: step \(n) reply not run", detail: why)
                onStatus?(.running("step \(n) · \(intent.isEmpty ? "step \(n)" : intent) ✗ \(why)"))
                trail.begin(number: n, intent: intent.isEmpty ? "step \(n)" : intent)
                trail.end(number: n, failure: why)
                onTrail?(trail)
                record(StepRecord(intent: intent, actions: [], failure: why))
                // An empty reply cannot go into the history (the API refuses an empty assistant turn): the same turn
                // goes again with the nudge.
                if reply.content.isEmpty {
                    // A results turn takes the new step number; the first turn stays as it was (step 1 carries the request).
                    if pending.results != nil {
                        // Added to the note, which may carry the user's words or a resume note the model has not seen.
                        if pending.note?.contains(builder.nudge) != true {
                            pending.note = [pending.note, builder.nudge].compactMap { $0 }.joined(separator: "\n")
                        }
                        pending.request.step = n + 1
                    }
                    continue
                }
                convo.commit(reply: reply.content)
                if let listing { ledger?.commit(listing) }
                pending = PendingTurn(request: screenRequest(goal, n + 1, maxSteps, observation, picture),
                                      results: turn.toolResults(calls: reply.calls),
                                      note: reply.calls.isEmpty ? builder.nudge : Self.voidedNote(reply, turn))
                continue
            }
            badReplies = 0
            convo.commit(reply: reply.content)
            if let listing { ledger?.commit(listing) }

            stepsRun = n
            if turn.begun, turn.failure != ActionExecutor.cancelled {
                trail.end(number: n, failure: turn.failure)
                trail.phase = .reading
                onTrail?(trail)
            }
            settleTimes.append(Self.ms(settled))
            let timing = StepTiming(observeMs: observeMs, modelMs: modelMs, actMs: turn.actMs, settleMs: Self.ms(settled))
            stepTimings.append(timing)
            PipelineLog.info("task: step \(n) \(timing.line)")
            onStep?(n, IntentStep(intent: intent, status: Self.status(turn.terminal), actions: turn.ran), settled, turn.failure)
            if let failure = turn.failure, failure != ActionExecutor.cancelled { onStatus?(.running("step \(n) · \(intent) ✗ \(failure)")) }
            if isCancelled { return .ended(await finish(.stopped)) }
            if !turn.ran.isEmpty, let loop = repeats.record(turn.ran) {
                record(StepRecord(intent: intent, actions: turn.ran, failure: turn.failure, targets: turn.targets), names: names)
                return .ended(await finish(.stuck(loop == .same ? Self.repeating : Self.alternating)))
            }

            switch turn.terminal {
            case .ignore?:
                return .ended(await finish(.ignored, hud: n > 1 ? Self.stoppedHUD(intent) : nil))
            case .stuck(let reason)?:
                record(StepRecord(intent: intent, actions: turn.ran, failure: turn.failure, targets: turn.targets), names: names)
                // The agent harness's longer reason (plan A4): its first sentence on the one-line row.
                return .ended(await finish(.stuck(keepsSlipFixes ? reason : AgentText.row(reason).line)))
            case .answer(let text, _)?:
                // A question (plan C6): the answer goes on the panel and the task ends; the answer itself runs nothing.
                record(StepRecord(intent: intent, actions: turn.ran, failure: turn.failure, targets: turn.targets), names: names)
                let shown = executor.answerPanel.show(title: Self.answerTitle, answer: text)
                return .ended(await finish(.done(shown ? AnswerPanelContent.rowLine : Self.clipped(text, to: Self.questionLimit))))
            case .ask(let question, let id)?:
                guard let said = await ask(question, n: n, whole: !keepsSlipFixes) else {
                    return .ended(await finish(isCancelled ? .stopped : .stuck(Self.noAnswer)))
                }
                record(StepRecord(intent: question, actions: turn.ran, failure: turn.failure, userAnswer: String(said.prefix(Self.answerLimit)),
                                  targets: turn.targets), names: names)
                turn.results[id] = ToolResult(id: id, text: "asked", answer: said)
            case .teach(let step, let id)?:
                record(StepRecord(intent: step.line, actions: turn.ran, failure: turn.failure, targets: turn.targets), names: names)
                guard let result = await teachStep(step, id: id, turn: turn, goal: goal, mode: mode) else {
                    return .ended(await finish(isCancelled ? .stopped : .stuck(Self.noAnswer)))
                }
                if let ended = turn.ended { return .ended(await finish(ended.outcome, hud: ended.hud)) }
                turn.results[id] = result
            case .done(let summary, let id)?:
                if n > maxSteps, !(turn.ran.isEmpty || confirms) { return .ended(await finish(.stuck(Self.stepLimit))) }
                let verdict = confirms ? .accept(saveRoute: true) : DoneCheck.verdict(actions: turn.ran, confirmEnabled: config.confirmDone)
                if verdict == .confirm {
                    // Said done with actions: read the screen they left and ask once more before believing it.
                    record(StepRecord(intent: summary, actions: turn.ran, targets: turn.targets, claimedDone: true), names: names)
                    claimed = Claim(intent: summary, actions: turn.ran, labels: labels, readings: turn.readings)
                    turn.answer(id, "said done: check the screen below. If the goal is met, call done alone; if not, continue.")
                    break
                }
                routeAllowed = verdict == .accept(saveRoute: true)
                var finalIntent = confirms || turn.ran.isEmpty ? confirming?.intent ?? summary : summary
                // The agent harness (plan A4): a summary longer than the row shows whole on the answer panel, and its
                // first sentence on the row.
                if !keepsSlipFixes {
                    let row = AgentText.row(finalIntent)
                    if !row.whole { _ = executor.answerPanel.show(title: Self.doneTitle, answer: finalIntent) }
                    finalIntent = row.line
                }
                let shown = turn.readings.isEmpty ? confirming?.readings ?? [] : turn.readings
                let hud = shown.first.map { "\(finalIntent) — \($0.prefix(80))" }
                let doneRecord = StepRecord(intent: summary, actions: turn.ran, targets: turn.targets)
                guard MediaSignal.wantsPlayback(goal: playbackGoal) else {
                    record(doneRecord, names: names)
                    return .ended(await finish(.done(finalIntent), hud: hud))
                }
                // A goal to play something is done when it plays, not when the page loaded.
                let start = beginSettle()
                (observation, labels) = await settle(mode: mode, readings: turn.screenReadings, found: turn.found)
                settled = start.duration(to: .now)
                lastSeen = observation
                if isCancelled { return .ended(await finish(.stopped)) }
                guard observation.media == .paused else {
                    record(doneRecord, names: names)
                    return .ended(await finish(.done(finalIntent), hud: hud))
                }
                record(StepRecord(intent: summary, actions: turn.ran, failure: Self.notPlaying, targets: turn.targets), names: names)
                if askedAgainForMedia || n >= maxSteps { return .ended(await finish(.stuck(Self.notPlaying))) }
                askedAgainForMedia = true
                turn.answer(id, "\(Self.notPlaying): the Media line does not read playing", error: true)
                picture = await conversationPicture(observation)
                pending = PendingTurn(request: screenRequest(goal, n + 1, maxSteps, observation, picture),
                                      results: turn.toolResults(calls: reply.calls))
                continue
            case nil:
                record(StepRecord(intent: intent, actions: turn.ran, failure: turn.failure, targets: turn.targets), names: names)
                if n >= maxSteps { return .ended(await finish(.stuck(Self.stepLimit))) }
            }
            // The step is over: its marks come down before the fresh screen is read.
            if !turn.marks.isEmpty { turn.marks = []; annotator?.hideMarks() }
            // The fresh screen for the results turn.
            let acted = observation
            let start = beginSettle()
            (observation, labels) = await settle(mode: mode, readings: turn.screenReadings, after: turn.ran.isEmpty ? nil : turn.ran,
                                                 found: turn.found)
            if isCancelled { return .ended(await finish(.stopped)) }
            await annotateTabs(&observation)
            settled = start.duration(to: .now)
            markScreenChange(from: acted, to: observation)
            lastSeen = observation
            picture = await conversationPicture(observation)
            if isCancelled { return .ended(await finish(.stopped)) }
            pending = PendingTurn(request: screenRequest(goal, n + 1, maxSteps, observation, picture),
                                  results: turn.toolResults(calls: reply.calls), note: Self.voidedNote(reply, turn))
        }
    }

    static let answerTitle = "Answer"
    static let doneTitle = "Done"

    /// The classic loop's fixes for a small model's slips (NH-90) and its 200-character texts: on for the classic
    /// harness, off for the agent harness (plan A4), which runs a capable model's calls and text as it wrote them.
    var keepsSlipFixes: Bool { agent == nil }

    static func isDone(_ terminal: ConversationTurn.Terminal?) -> Bool { if case .done? = terminal { true } else { false } }

    /// The next turn's word on a reply the user cut off after some of its calls ran.
    static func cutOffNote(_ turn: ConversationTurn) -> String {
        "Your last reply was cut off because the user spoke, and is not kept. Of its calls, these ran: "
            + ranLines(turn).joined(separator: "; ")
    }

    static func ranLines(_ turn: ConversationTurn) -> [String] { turn.order.compactMap { turn.results[$0]?.text } }

    static let cutOffBySurprise = "cut off: the screen changed"

    /// Pauses after a takeover until the user says a resume phrase (true); any other words, a stop or
    /// `takeoverPauseSeconds` of silence end the task (false).
    private func waitToResume(n: Int) async -> Bool {
        onStatus?(.running("step \(n) · \(Self.pausedLine)"))
        let reply = await awaitAnswer(.resume, timeout: .seconds(config.takeoverPauseSeconds))
        guard !isCancelled, let reply, TaskPause.isResume(reply, attention: config.attentionGate) else { return false }
        PipelineLog.info("task: step \(n) resumed after a takeover")
        onResume?()
        return true
    }

    /// Calls from an attempt the API declined mid-reply ran but are not in the history: the next turn says what
    /// became of them, as text.
    static func voidedNote(_ reply: TurnEnd, _ turn: ConversationTurn) -> String? {
        guard !reply.voided.isEmpty else { return nil }
        let lines = turn.toolResults(calls: reply.voided).map(\.text)
        return "Before the reply switched models, these calls were handled: " + lines.joined(separator: "; ")
    }

    /// Sends the pending turn and reads its reply, running each call as it is released. A transient failure before
    /// any action ran is asked again under `RetryPolicy`; a refused picture is dropped once; a malformed request, or
    /// a stream that breaks after an action ran, falls back.
    private func streamTurn(_ transport: any ConversationTransport, builder: ConversationRequestBuilder,
                            convo: inout Conversation, pending: inout PendingTurn, turn: ConversationTurn,
                            goal: String, mode: Mode) async -> Streamed {
        var retry = 0
        var droppedPicture = false
        streaming = true
        defer { streaming = false }
        while true {
            convo.setPending(pending.content)
            let body = builder.body(convo)
            var stream = ConversationStream()
            var end: TurnEnd?
            var thrown: (any Error)?
            var failedEvent: (status: Int, kind: String)?
            // Plan V4: a sheet, a window or an app switch nothing of the agent's explains cuts the reply off.
            let watch = watchForSurprise(turn)
            defer { watch?.cancel() }
            await runCancellable { [weak self] in
                guard let self else { return }
                let lines = await transport.turn(body: body)
                do {
                    reading: for try await line in lines {
                        for event in stream.feed(line) {
                            switch event {
                            case .call(let call): await self.handle(call, builder: builder, turn: turn, goal: goal, mode: mode)
                            case .end(let e): end = e
                            case .failed(let status, let kind): failedEvent = (status, kind)
                            case .switched: turn.switchModels()
                            }
                        }
                        if self.isCancelled || turn.ended != nil || self.interrupting { break reading }
                    }
                } catch {
                    thrown = error
                }
            }
            if interrupting { return .interrupted }
            if isCancelled { return .end(.stopped, hud: nil) }
            if let ended = turn.ended { return .end(ended.outcome, hud: ended.hud) }
            if let end { return .reply(end, ms: Self.ms(turn.started.duration(to: now()))) }
            if turn.acted {
                PipelineLog.info("task: step \(turn.n) stream broke after an action ran; finishing in the classic loop")
                return .fallBack
            }
            let error: IntentError
            if let failedEvent { error = .http(failedEvent.status, failedEvent.kind) }
            else if let e = thrown as? IntentError { error = e }
            else if thrown is CancellationError { return .end(.stopped, hud: nil) }
            else { error = .network(NSError(domain: "NoHands.ConversationStream", code: thrown == nil ? 1 : 2)) }
            if case .cancelled = error { return .end(.stopped, hud: nil) }
            if case .http(let status, let text) = error {
                switch ConversationFallback.classify(status: status, body: text, hadPicture: pending.hasPicture && !droppedPicture) {
                case .transient: break
                case .withoutPicture:
                    droppedPicture = true
                    pending.request.vision = .unavailable("the picture was refused")
                    turn.picture = nil
                    PipelineLog.info("task: step \(turn.n) http \(status), sending again without the picture")
                    continue
                case .classic(let counts):
                    if counts { conversationLedger.reject() }
                    PipelineLog.info("task: step \(turn.n) http \(status), finishing in the classic loop"
                                     + (counts ? " (rejection \(conversationLedger.rejections) this session)" : ""))
                    return .fallBack
                case .fail: return .end(.failed(PipelineText.hud(for: error) ?? "error"), hud: nil)
                }
            }
            retry += 1
            let failure = error.retryFailure
            let retryAfter = await resolver.takeRetryAfter()
            guard let wait = RetryPolicy.delay(for: failure, retry: retry, retryAfter: retryAfter,
                                               elapsed: turn.started.duration(to: now()), deadline: callDeadline, jitter: random()) else {
                return .end(.failed(PipelineText.hud(for: error) ?? "error"), hud: nil)
            }
            PipelineLog.info("task: step \(turn.n) retry \(retry) after \(Self.ms(wait))ms (\(failure.label))")
            onStatus?(.running("step \(turn.n) · \(Self.retrying)"))
            let sleep = self.sleep
            await runCancellable { await sleep(wait) }
            if interrupting { return .interrupted }
            if isCancelled { return .end(.stopped, hud: nil) }
            turn.order = []; turn.results = [:]; turn.held = []; turn.valid = 0; turn.failure = nil; turn.addresses = TypedAddressGuard.Batch()
            turn.terminal = nil; turn.stopped = false
        }
    }

    /// One released tool call: decoded, then run (or held, in a confirming turn) unless the batch already stopped.
    private func handle(_ call: ToolCall, builder: ConversationRequestBuilder, turn: ConversationTurn, goal: String, mode: Mode) async {
        turn.order.append(call.id)
        guard !turn.stopped, !interrupting else { turn.answer(call.id, ToolResult.notRun, error: true); return }
        switch builder.decode(call) {
        case .rejected(let reason):
            let raw = call.inputIsObject ? "" : " (INVALID_JSON: \(call.input.prefix(120)))"
            turn.fail(call.id, Self.badReply + reason + raw)
        case .done(let summary): turn.valid += 1; turn.terminal = .done(summary, id: call.id); turn.stopped = true
        case .stuck(let reason): turn.valid += 1; turn.terminal = .stuck(reason); turn.stopped = true; turn.answer(call.id, "stuck")
        case .ask(let question): turn.valid += 1; turn.terminal = .ask(question, id: call.id); turn.stopped = true
        case .answer(let text): turn.valid += 1; turn.terminal = .answer(text, id: call.id); turn.stopped = true; turn.answer(call.id, "shown")
        case .act(let action, let expect):
            turn.valid += 1
            if action == .ignore { turn.terminal = .ignore; turn.stopped = true; turn.answer(call.id, "ignored"); return }
            if turn.holding { turn.held.append((call.id, [action], expect)); return }
            await runAct(call.id, [action], expect, turn: turn, goal: goal, mode: mode)
            // A surprise came while that action ran: it finished; the reply stops here (plan V4).
            if interrupting, surprise != nil { inFlight?.cancel() }
        case .actions(let actions):
            turn.valid += 1
            if turn.holding { turn.held.append((call.id, actions, nil)); return }
            await runAct(call.id, actions, nil, turn: turn, goal: goal, mode: mode)
            if interrupting, surprise != nil { inFlight?.cancel() }
        case .zoom(let region):
            turn.valid += 1
            await runZoom(call.id, region, turn: turn)
        case .annotate(let mark):
            turn.valid += 1
            putUp(call.id, mark, turn: turn)
        case .showStep(let step):
            turn.valid += 1; turn.terminal = .teach(step, id: call.id); turn.stopped = true
        }
    }

    /// A `zoom` (plan V6): the region of the turn's frame captured again at the display's own pixels, returned as the
    /// call's image. It reads the screen and changes nothing; secure input and a focused password field withhold it
    /// as they withhold every picture.
    private func runZoom(_ id: String, _ region: CGRect, turn: ConversationTurn) async {
        guard case .image(let shot)? = turn.picture else { turn.fail(id, "FAILED: \(ScreenshotGeometry.needsPictureReason)"); return }
        guard let provider = conversationShots else { turn.fail(id, "FAILED: screen capture is off"); return }
        if let why = ConversationPicture.withheld(observation: turn.observation, secureInput: provider.secureInputActive()),
           why != ConversationPicture.surfaceOpen {
            turn.fail(id, "FAILED: \(why)"); return
        }
        switch PixelTools.zoom(region, shot: shot, displays: LiveFrameEncoder.displays()) {
        case .failure(let refusal): turn.fail(id, "FAILED: \(refusal.reason)")
        case .success(let plan):
            switch await provider.capture(region: plan.screenRect, size: plan.imageSize) {
            case .image(let closer):
                let w = Int(closer.imageSize.width), h = Int(closer.imageSize.height)
                turn.results[id] = ToolResult(id: id, text: "zoomed: \(w)x\(h) pixels; coordinates stay in the full picture's pixels",
                                              image: closer.jpeg)
            case .notGranted: turn.fail(id, "FAILED: screen recording not granted")
            case .failed: turn.fail(id, "FAILED: screen capture failed")
            }
        }
    }

    /// One `act` call through the shared guards and executor, then its expectation on the fresh screen.
    func runAct(_ id: String, _ called: [Action], _ expect: ExpectedOutcome?, turn: ConversationTurn,
                        goal: String, mode: Mode) async {
        // The turn's earlier calls count, as a classic step's earlier actions do: a bare Return right after an address
        // the guard opened instead of typing is dropped.
        let actions = keepsSlipFixes ? called.flatMap { turn.addresses.rewrite($0, goal: goal) } : called
        if actions.isEmpty { turn.answer(id, Self.droppedReturn); return }
        // A number that went away from the agent harness's list is refused, never resolved to what holds its place.
        if let why = turn.listing?.refusal(for: actions, overlay: overlay.state) { turn.fail(id, "FAILED: \(why)"); return }
        // The picture predates the batch: a point is only valid before anything else ran.
        if turn.actCalls > 0, ScreenshotGeometry.holdsPoint(actions) { turn.fail(id, ScreenshotGeometry.notFirstReason); return }
        // Name binding points the step's first click at the list the model read; a later call resolves live.
        let first = turn.actCalls == 0
        turn.actCalls += 1
        turn.acted = true
        let summary = ActionSummary.described(actions, targets: Self.targets(actions, labels: turn.labels, overlay: overlay.state))
        if turn.firstActionMs == nil { turn.firstActionMs = Self.ms(turn.started.duration(to: now())) }
        if !turn.begun {
            turn.begun = true
            onStatus?(.running("step \(turn.n) · \(summary)"))
            trail.begin(number: turn.n, intent: summary, actions: actions)
            trail.phase = .acting
            onTrail?(trail)
        }
        turn.targets.merge(Self.targets(actions, labels: turn.labels, overlay: overlay.state)) { $1 }
        // Plan V4: what the screen looked like before a press, to check it afterwards (agent harness only).
        let check = expect == nil ? beginCheck(actions, turn: turn) : nil
        let result = await act(actions, n: turn.n, intent: summary, goal: goal, mode: mode, labels: turn.labels,
                               observation: turn.observation, picture: turn.picture, pointsNeedPicture: true,
                               bindNames: first && keepsSlipFixes)
        // What appears from here on for a moment is this action's doing, not a surprise (plan V4).
        if agent != nil { actionEnded(expect: expect) }
        switch result {
        case .end(let outcome, let hud):
            turn.ended = (outcome, hud)
            turn.stopped = true
        case .acted(let failure, let ms):
            turn.actMs += ms
            turn.ran += actions
            turn.readings += executor.takeReadings()
            let data = executor.takeCallData()
            turn.found = executor.takeFound() ?? turn.found
            if let failure { turn.fail(id, "FAILED: \(failure)"); turn.failure = failure; return }
            guard let expect else {
                // A press that showed nothing stops the batch: the rest was planned on it having worked, and doing
                // it again blindly could submit twice. Without enough to see, the result claims nothing.
                var verdict = ActionVerdict.unknown
                if let check { verdict = await finishCheck(check) }
                switch verdict {
                case .confirmed(let why): turn.answer(id, "ok; " + why, data: data)
                case .noEffect(let why): turn.fail(id, why)
                case .unknown: turn.answer(id, "ok", data: data)
                }
                return
            }
            let checking = now()
            let fresh = await settle(mode: mode, readings: turn.screenReadings, after: actions, found: turn.found)
            turn.checkMs += Self.ms(checking.duration(to: now()))
            switch expect.check(fresh.observation) {
            case .met: turn.answer(id, "ok; the expected screen is showing", data: data)
            case .unchecked(let why): turn.answer(id, "ok; expectation not checked: \(why)", data: data)
            case .missed(let why): turn.fail(id, "expectation missed: \(why)")
            }
        }
    }

    static let droppedReturn = "not run: the address before it was opened directly"

    /// Asks the model's question and waits for the spoken answer; nil on silence, a timeout or a stop.
    /// `whole`: the agent harness speaks the whole question and shows its first sentence on the row (plan A4).
    private func ask(_ question: String, n: Int, whole: Bool = false) async -> String? {
        let shown = whole ? AgentText.row(question).line : Self.clipped(question, to: Self.questionLimit)
        if isCancelled { return nil }
        onStatus?(.running("step \(n) · ? \(shown)"))
        onPrompt?(.question(whole ? question : shown))
        trail.begin(number: n, intent: shown)
        trail.phase = .reading
        onTrail?(trail)
        let reply = await awaitAnswer(.question, timeout: Self.answerTimeout)
        if isCancelled { return nil }
        guard let said = reply?.trimmingCharacters(in: .whitespacesAndNewlines), !said.isEmpty else { return nil }
        taskAnswers.append(said)
        trail.end(number: n, failure: nil)
        onTrail?(trail)
        return said
    }

    /// The task leaves the conversation: what the turn ran is recorded, and the classic loop takes the current screen.
    private func handBack(_ turn: ConversationTurn, n: Int, goal: String, mode: Mode, names: [Int: UIElementInfo]) async -> ConversationEnd {
        let titles = routes == nil ? [:] : names.mapValues(\.title)
        if turn.acted {
            record(StepRecord(intent: ActionSummary.described(turn.ran, targets: turn.targets), actions: turn.ran,
                              failure: turn.failure, targets: turn.targets), names: titles)
            stepsRun = n
        }
        _ = beginSettle()
        var screen = await settle(mode: mode, readings: turn.screenReadings, after: turn.ran.isEmpty ? nil : turn.ran, found: turn.found)
        if isCancelled { return .ended(await finish(.stopped)) }
        await annotateTabs(&screen.observation)
        return .fallBack(steps: turn.acted ? n : n - 1, screen: screen)
    }

    /// The request whose screen block goes in a results turn.
    private func screenRequest(_ goal: String, _ step: Int, _ maxSteps: Int, _ o: ScreenObservation, _ picture: VisionInput?) -> StepRequest {
        StepRequest(goal: goal, step: step, maxSteps: maxSteps, history: [], observation: o, vision: picture)
    }

    /// The picture for a step of the conversation, or why there is none; nil when its screenshots are off.
    func conversationPicture(_ observation: ScreenObservation) async -> VisionInput? {
        guard let provider = conversationShots else { return nil }
        // The agent harness sends the live frame of the window's display (V2); the window picture is the fallback.
        if let live = await liveTurnPicture(observation, secureInput: provider.secureInputActive()) { return live }
        if let why = ConversationPicture.withheld(observation: observation, secureInput: provider.secureInputActive()) {
            return .unavailable(why)
        }
        var badges: [Int: UIElementInfo] = [:]
        if case .labels(let shown) = overlay.state { badges = shown }
        switch await captureCancellable(badges: badges, from: provider, maxSide: WindowScreenshotter.conversationMaxSide) {
        case .image(let shot): return .image(shot)
        case .notGranted: return .unavailable("screen recording not granted")
        case .failed: return .unavailable("screen capture failed")
        }
    }

    private static func status(_ terminal: ConversationTurn.Terminal?) -> StepStatus {
        switch terminal {
        case .done?: .done
        case .stuck?: .stuck
        case .ask?, .teach?: .ask
        case .answer?: .done
        case .ignore?: .ignore
        case nil: .continue
        }
    }
}
