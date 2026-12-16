import Foundation
import NoHandsCore

public enum TaskOutcome: Equatable, Sendable {
    case done(String)
    case stuck(String)
    case ignored
    case stopped
    /// The resolver failed; the message is the HUD text.
    case failed(String)

    /// Exit status for `nohands-cli task`: 0 for done (and ignored), 2 for stuck, failed or stopped.
    public var exitStatus: Int32 {
        switch self {
        case .done, .ignored: 0
        case .stuck, .failed, .stopped: 2
        }
    }
}

/// Drives one spoken goal to completion: observe → resolve one step → act → settle → repeat.
/// Guards: step cap (`maxTaskSteps`), repeat and alternation detection, `cancel()`. A `done` that came with actions is
/// confirmed on the next screen (`confirmDone`), a reply that does not decode is not run, and a transient model failure
/// is retried (`RetryPolicy`).
@MainActor public final class TaskRunner {
    static let stepLimit = "step limit reached"
    static let repeating = "repeating the same action"
    static let alternating = "going back and forth between two actions"
    /// The row while a failed model call waits to be asked again (NH-194).
    nonisolated static let retrying = "model busy, trying again"
    /// A reply that was not run: the step's failure, which the model reads in History.
    static let badReply = "reply not run: "
    static let cutOff = "reply cut off at the token limit"
    /// Bad replies in a row that end the task.
    static let maxBadReplies = 2
    static let notPlaying = "not playing yet"
    static let pollInterval = 250
    static let minSettleMs = 300
    /// The most a wait for a new window may take. The event can miss a window that appears before the wait starts,
    /// so the rest of `settleMs` is polled instead of spent waiting.
    static let windowWaitMs = 1500
    /// How long a capture may take before the step goes on without a picture.
    static let captureDeadline: Duration = .seconds(2)
    static let looking = "looking at the screen"
    static let noAnswer = "no answer"
    /// The most of a question the row shows, and of the user's answer History keeps.
    static let questionLimit = 80
    static let answerLimit = 200
    /// How long a step held for a spoken yes, or a question the model asked, waits for the answer.
    nonisolated static let answerTimeout: Duration = ConfirmAnswer.timeout

    let config: AppConfig
    let resolver: any IntentResolving
    let executor: ActionExecutor
    let observer: ScreenObserver
    /// The front app's bundle ID for the shortcut guard (NH-210); tests may pin it.
    var frontmostBundleID: @MainActor () -> String? = { FrontmostApp.shared.bundleID }
    /// The installed packs, whose guarded chords the shortcut check reads in task steps (NH-210); set by `VoicePipeline.setPacks`.
    var packs: PackSet = .builtIns
    let overlay: any OverlayPresenting
    /// Takes the vision fallback's picture; nil (flag off, local backend) means no step ever gets one.
    let screenshots: (any ScreenshotProviding)?
    /// Takes the conversation loop's pictures (NH-206); nil when `taskScreenshots` is off or the backend is local.
    let conversationShots: (any ScreenshotProviding)?
    /// Live view (plan V1): the capture stream of a task on the agent harness; made on first use. Test hook.
    var liveView: (any LiveFrameCapturing)?
    /// The earlier moments (plan V3) taken with the turn pictures since the last turn was sent; the conversation loop
    /// moves them into the turn it sends (`takeTurnMoments`).
    var turnMoments: [EarlierMoment] = []
    /// The session's malformed-request count that keeps tasks on the classic loop (NH-206). Test hook.
    var conversationLedger = ConversationLedger.shared
    /// The agent harness's model and budget (plan A3), set from `config.agentSettings` when `agentHarness` is `agent`;
    /// nil runs the classic conversation loop exactly as before: `intentModel`, `intentEffort`, `maxTaskSteps`, no cap.
    public var agent: AgentSettings?
    /// The agent harness's numbering for a screen read again inside a turn (plan V5, `ElementListing.numbering`): set
    /// by the conversation loop for its turn, nil elsewhere, where the read's own numbers are the model's.
    var turnNumbering: ((ScreenObservation, [Int: UIElementInfo]) -> [Int: UIElementInfo])?
    /// Teach mode (plan U2): the walk's steps, the user's own input while a step waits, and why code ended the wait.
    var teachWalk = TeachWalk()
    var learnerActed = false
    var teachAdvanced: TeachAdvance.Why?
    /// How often a waiting teach step reads the screen to see whether the user did it. Test hook.
    var teachPoll: Duration = .milliseconds(700)
    /// Local memory (plan S9) for the agent harness's recipient step; set by the pipeline. Nil: nothing is kept or asked.
    weak var memory: (any MemoryKeeping)?
    /// The agent harness's recipients resolved this task (plan A2), by service and words, so "which Emily?" is asked once.
    var resolvedRecipients: [String: ResolvedRecipient] = [:]
    /// What the user said back to this task's questions: their words, as much as the goal is (H1).
    var taskAnswers: [String] = []
    /// The wall clock and time zone for the agent harness's date line. Test hook.
    var today: @MainActor () -> (Date, TimeZone) = { (Date(), .current) }
    /// Claude's running totals (plan H2): a task on Claude starts the task sum, and each request first checks today's
    /// spend against `claudeDailyCapUSD`.
    var meter: ClaudeUsageMeter = .shared

    /// The daily cap's line when today's Claude spend is at the cap and this task runs on Claude, else nil.
    func dailyCapLine() -> String? {
        config.effectiveBackend == .claude ? meter.dailyCapLine(capUSD: config.claudeDailyCapUSD) : nil
    }

    /// The conversation request for the task's harness: the agent settings when set, else the classic keys.
    func conversationBuilder(harness kind: HarnessKind, teach: Bool = false) -> ConversationRequestBuilder {
        agent.map { settings in
            // Pixel tools point at the turn's picture: with task screenshots off there is none, so none are offered.
            var settings = settings
            if conversationShots == nil { settings.pixelTools = false }
            return ConversationRequestBuilder(agent: settings, harness: kind, teach: teach)
        } ?? ConversationRequestBuilder(model: config.intentModel, effort: config.intentEffort, harness: kind)
    }
    /// Saved routes (NH-46); nil (the CLI, most tests) means no task is hinted with a route or saves one.
    let routes: (any RouteStoring)?
    /// Test hook: shortens the capture deadline.
    var captureDeadline = TaskRunner.captureDeadline
    /// The capture being waited for, if any. `cancel()` resumes it so a hung capture cannot hold up a stop.
    private var captureWait: CheckedContinuation<ScreenshotResult, Never>?
    /// Identifies the current wait, so a capture or deadline that finishes late cannot resume a newer one.
    private var captureWaitID = 0
    /// The task paused for a spoken answer, if any. `answer(_:)` resumes it with the words, `cancel()` and the
    /// timeout with nil. The caller decides what counts as yes.
    private var answerWait: CheckedContinuation<String?, Never>?
    /// What the open answer wait is for, so the pipeline can route a question's answer differently from a confirm.
    /// `resume`: a task paused because the user took over waits for "continue" (NH-227).
    /// `teach`: a teach step waits for the user to do it (plan U2); code may end the wait (`endAnswerWait`).
    public enum AnswerKind: Equatable, Sendable { case confirm, question, resume, teach }
    public private(set) var awaitedAnswer: AnswerKind?
    /// Set when the user did not say yes to a skill's question or draft: the task ends there, as for a guarded button.
    var skillDeclined = false
    /// Identifies the current answer wait, so a timeout that fires late cannot resume a newer one.
    private var answerWaitID = 0
    /// agent-desktop, when installed and chosen. The task's harness kind is decided by the first observation.
    private let harness: (any DesktopHarness)?
    /// The harness the running (or last) task observes through; `.native` after a fallback. Set by the first observation.
    public internal(set) var taskHarness: HarnessKind = .native
    /// One line for the CLI step log: the harness the task ran on, with the reason when it fell back.
    public var harnessReport: String {
        taskHarness == .agentDesktop ? "agent-desktop" : "native" + (harnessFallbackReason.map { " (fallback: \($0))" } ?? "")
    }
    /// Why the task is on the native harness although one was loaded: agent-desktop could not read the frontmost app.
    public private(set) var harnessFallbackReason: String?
    private var sessionID: String?
    /// Overlays (sheet, menu, …) the last step's actions left open, read from the harness once per settle so every
    /// poll of that settle observes the same surface (reading clears the harness's copy).
    private var pendingSurfaces: [String] = []
    let sleep: @Sendable (Duration) async -> Void
    /// Measures observation time (injected so tests are deterministic).
    let now: @Sendable () -> ContinuousClock.Instant
    /// The jitter of a retry wait, in 0..<1 (injected so tests are deterministic).
    let random: @Sendable () -> Double
    /// Time spent reading the screen since the current settle began, for the step's `StepTiming`.
    var observedMs = 0
    /// Whether the `done` the task is ending on may save a route (`DoneCheck`).
    var routeAllowed = false
    /// Set by `replayRoute` for one run (plan L9): the run ends after the replay attempt and never asks the model.
    var replayOnly = false
    /// How that run's replay ended.
    var localReplay: LocalReplay = .none

    /// Which browser tabs and windows are the user's and which the task opened; one per task.
    private var ledger = TabLedger()
    /// Set after a step that navigated: the next browser observation's active tab is the task's.
    private var markTaskTab = false
    /// True until the task's first observation has been annotated.
    private var atTaskStart = true
    /// Set by `cancel()`, cleared when a run starts. Readable so tests can tell which runner a stop reached.
    var cancelled = false
    /// While a plan runs, the element cap for each observation (the model is not sent those lists); nil otherwise.
    private var planLimit: Int?
    /// The steps of the current (or last) `run`, kept so `finish` can hand them to the next request as an `EarlierTask`.
    var history: [StepRecord] = []
    /// The last screen the task read, for the same reason.
    var lastSeen: ScreenObservation?
    /// What a follow-up can refer to: set when a run ends `done`, `stuck` or `stopped`, nil when it ends `ignored` or
    /// `failed`. Its goal chains the earlier goal with the follow-up's words, so a second follow-up still sees the first.
    public private(set) var lastTask: EarlierTask?
    var runGoal = ""
    /// The commands that ran before the current run (NH-235), as its requests carry them.
    var runRecent: [RecentCommand] = []
    /// What the user told NoHands to remember (plan S9), as `MemoryBook.promptLines`: the Claude conversation sends it.
    var runMemory: [String] = []
    /// The fast reading that found nothing and sent the current run's goal here (NH-240), as its requests carry it.
    var runMisread: Misread?
    /// The route this task was hinted with, and the one it saved (NH-46); both nil at the start of every task. "Forget
    /// that route" drops both.
    public internal(set) var lastMatched: Route?
    public private(set) var lastSaved: Route?
    /// Whether the current run follows an earlier task: a follow-up neither gets a route nor saves one.
    var runIsFollowUp = false
    /// Per step of `history`, the title each label number had on that step's screen, so a route is saved by name.
    var stepNames: [[Int: String]] = []
    /// While routes are kept: per step of `history` (by index), the screen it acted on and the one its settle left, so
    /// a finished task can be compiled into a route that replays (NH-213).
    var stepScreens: [Int: RouteScreens] = [:]
    /// The task's first screen: where a compiled route starts.
    var taskStart: ScreenObservation?
    /// Steps the current (or last) `run` replayed from a saved route; nil when it did not run from one (NH-213).
    public internal(set) var routeSteps: Int?
    /// The failure count a route saved after a replay that handed over keeps.
    var carriedFailures = 0
    /// Steps whose actions were executed in the current (or last) `run`.
    public internal(set) var stepsRun = 0
    /// Each step's settle wait in ms, in the order `onStep` reported them, for the current (or last) `run`.
    public internal(set) var settleTimes: [Int] = []
    /// Where each executed step's time went, in the same order, for the current (or last) `run`. Each is also logged.
    public internal(set) var stepTimings: [StepTiming] = []
    /// The in-flight resolve or execute; `cancel()` cancels it so an HTTP request or `wait` aborts.
    var inFlight: Task<Void, Never>?
    /// Diagnostics hook (the CLI prints steps with it; the app leaves it nil). Called after each executed step with
    /// the step number, the step, how long the settle before it took, and the executor's failure (nil on success).
    public var onStep: ((_ n: Int, _ step: IntentStep, _ settle: Duration, _ failure: String?) -> Void)?
    /// The prompt's status as the task goes: each step as it starts, a step's failure, and the finish line. The
    /// pipeline puts it on the prompt's row; the CLI prints it.
    public var onStatus: ((PromptStatus) -> Void)?
    /// Called when the task starts waiting for an answer: the question the model asked, or the irreversible step it
    /// holds for a spoken yes. The pipeline speaks it at the `all` level (NH-60); the board shows the same words.
    public var onPrompt: ((FeedbackCue) -> Void)?
    /// NoHands' line now playing or just played (the pipeline's speaker): an answer wait's timeout does not run while it
    /// plays (plan P5).
    public var spokenLine: (@MainActor () -> SpokenLine?)?
    /// True once a step of the current (or last) `run` read text the user did not say (clipboard, a field, the page,
    /// notifications) or rewrote the selection: its finish line may repeat that text, so it is spoken only at `all`.
    public internal(set) var readText = false
    /// The steps so far as data, for the corner panel: emitted when the run starts (empty), when a step starts, when
    /// it ends and when the run ends stuck. The CLI leaves it nil.
    public var onTrail: ((TaskTrail) -> Void)?
    var trail = TaskTrail(maxSteps: 1)
    /// The steps of the current (or last) `run`, with their times; the command log reads it when the task ends.
    public var currentTrail: TaskTrail { trail }

    /// The Claude token counts of the calls made since the last take (see `IntentResolving.takeUsage`).
    public func takeUsage() async -> [ClaudeUsage] { await resolver.takeUsage() }

    public init(config: AppConfig, resolver: any IntentResolving, executor: ActionExecutor,
                observer: ScreenObserver, overlay: any OverlayPresenting,
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
                random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
                harness: (any DesktopHarness)? = nil,
                screenshots: (any ScreenshotProviding)? = nil,
                routes: (any RouteStoring)? = nil) {
        self.config = config
        self.routes = config.routeMemory ? routes : nil
        self.screenshots = config.visionEnabled ? screenshots : nil
        self.conversationShots = config.conversationScreenshotsEnabled ? screenshots ?? WindowScreenshotter(ax: executor.ax) : nil
        self.harness = harness
        self.resolver = resolver
        self.executor = executor
        self.observer = observer
        self.overlay = overlay
        self.sleep = sleep
        self.now = now
        self.random = random
        // The agent harness (plan A1) runs on the agent's model and budget (plan A3); classic leaves `agent` nil.
        self.agent = config.agentHarness == .agent ? config.agentSettings : nil
    }

    // MARK: - Steering, pausing and early start (NH-227)

    static let pausedLine = "paused · say continue"
    static let heardCorrection = "correction heard"
    /// The row of an utterance that went to the running task.
    public static let addedToTask = "added to the task"
    /// The failure a step cut off by the user's correction is recorded with.
    static let cutOffByUser = "cut off: the user spoke"
    /// Words the user added while the task ran, sent with the next turn (conversation loop only). Words still here when
    /// `run` returns were never sent (the reply in flight ended the task): the pipeline runs them as a request.
    var steered: [String] = []
    /// A reply is streaming, or its calls run: a negation or a takeover can cut it off.
    var streaming = false
    /// The reply in flight was cut off on purpose (not a stop): the loop sends its turn again.
    var interrupting = false
    /// A takeover asked the conversation loop to pause at the next turn boundary.
    var pauseRequested = false
    /// A batch of actions runs now (`executeCancellable`).
    private(set) var executing = false
    /// Interrupt on surprise (plan V4): what appeared while the reply streamed, for the next turn's note; interrupts
    /// in a row and in this task (`Surprise.maxInARow`, `maxPerTask`); when the agent's last action ended (watcher ms).
    var surprise: String?
    var surprisesInARow = 0
    var surprisesInTask = 0
    var lastActionEndMs: Int?
    var lastActionExpected = false
    /// The current run is in the conversation loop.
    var inConversation = false
    /// Called when a paused task resumes, so the pipeline watches for a takeover again.
    public var onResume: (() -> Void)?

    /// A task runs in the conversation loop and can take the user's words now (not stopped, no answer awaited).
    public var acceptsSteering: Bool { inConversation && !isCancelled && awaitedAnswer == nil }

    /// The user's words for the running task, sent with its next turn; `cancelStep` cuts off a reply in flight first.
    public func steer(_ words: String, cancelStep: Bool) {
        guard inConversation else { return }
        steered.append(words)
        if cancelStep { interruptReply() }
    }

    /// The user took over the mouse or keyboard. In the conversation loop (pausing on, no answer awaited) the task
    /// pauses at the next turn boundary, cutting off a reply in flight (true); anywhere else it is cancelled (false).
    public func takeOver() -> Bool {
        // A teach step waits for exactly this (plan U2): noted, and the task goes on; the watch starts again after it.
        if awaitedAnswer == .teach, !isCancelled { learnerActed = true; return true }
        guard inConversation, config.takeoverPauseSeconds > 0, awaitedAnswer == nil, !isCancelled else {
            cancel()
            return false
        }
        pauseRequested = true
        stopLiveView()   // the user has the screen: no frames while paused
        interruptReply()
        // An action already running outside a streamed reply (a confirm turn's held acts) stops too, as before: the
        // user has the mouse or the keyboard now.
        if !streaming, executing { inFlight?.cancel() }
        return true
    }

    func interruptReply() {
        guard streaming else { return }
        interrupting = true
        inFlight?.cancel()
    }

    /// A screen read (and picture) taken while the request was still being spoken.
    struct Prepared { var observation: ScreenObservation; var picture: VisionInput?; var at: ContinuousClock.Instant }
    private var preparing: Task<Void, Never>?
    private var prepared: Prepared?
    /// The prepared picture, when the task's first screen is the prepared one; the conversation's first turn takes it.
    var earlyPicture: VisionInput?
    /// Early start is under way or ready (for tests and diagnostics).
    var hasPreparedStart: Bool { preparing != nil || prepared != nil }

    /// Early start: warms the model (conversation loop on Claude) and, on the native harness, reads the screen through
    /// the observer (which keeps that walk, NH-200) and takes the conversation picture. Nothing acts, nothing else is
    /// sent. One at a time; `run` takes it, `dropPrepared` drops it.
    public func prepare(mode: Mode) {
        guard preparing == nil, prepared == nil else { return }
        cancelled = false   // a stop of the last task must not stop this read (no task runs while preparing)
        let conversation = resolver.conversation != nil
            && LoopChooser.useConversation(loop: config.taskLoop, backend: config.effectiveBackend, hasTransport: true,
                                           rejections: conversationLedger.rejections)
        if conversation, let claude = resolver.conversation as? ClaudeIntentResolver {
            let body = conversationBuilder(harness: harness == nil ? .native : .agentDesktop).warmUpBody()
            Task { await claude.warmUp(body: body) }
        }
        guard harness == nil else { return }
        preparing = Task { [weak self] in
            guard let self else { return }
            self.taskHarness = .native
            let seen = await self.observeTimed(mode: mode).result
            // A walk that just exposed a Chromium page tree is not what the page will show: the task reads again.
            guard !Task.isCancelled, !self.observer.didJustExpose() else { return }
            var picture: VisionInput?
            if conversation, case .image(let shot)? = await self.conversationPicture(seen.observation) { picture = .image(shot) }
            guard !Task.isCancelled else { return }
            self.prepared = Prepared(observation: seen.observation, picture: picture, at: .now)
        }
    }

    /// The utterance was not a task: forget what early start prepared.
    public func dropPrepared() {
        preparing?.cancel()
        preparing = nil
        prepared = nil
    }

    /// Stops the running task at the next check (before a resolve or execute) and aborts the in-flight one.
    public func cancel() {
        cancelled = true
        stopLiveView()
        executor.draftCard.stop()   // a draft or question the task put up closes unsent
        inFlight?.cancel()
        endCaptureWait(with: .failed)
        endAnswerWait(with: nil)
    }

    /// True while the task is paused for a spoken answer: the pipeline then sends the user's next words to `answer`.
    public var isAwaitingAnswer: Bool { awaitedAnswer != nil }

    /// Hands the paused task the user's reply. Does nothing when no answer is awaited.
    public func answer(_ transcript: String) { endAnswerWait(with: transcript) }

    var isCancelled: Bool { cancelled || Task.isCancelled }

    /// `earlier` is the task this one follows up on (see `FollowUp.memory`); it goes on every request, and a follow-up
    /// is never planned (the plan prompt cannot see the earlier task). `recent` is what ran before this request
    /// (NH-235), sent with every step's request.
    public func run(goal: String, mode: Mode, earlier: EarlierTask? = nil, recent: [RecentCommand] = [],
                    misread: Misread? = nil, memory: [String] = []) async -> TaskOutcome {
        cancelled = false
        runRecent = recent
        // `privateCompose` (plan L6): on Claude, memory lines and private reads stay on the Mac for this run.
        let keepsPrivate = PrivateCompose.withholds(config)
        runMemory = keepsPrivate ? [] : memory
        executor.keepsPrivateReads = keepsPrivate
        defer { executor.keepsPrivateReads = false }
        runMisread = misread
        resolvedRecipients = [:]
        taskAnswers = []
        steered = []
        pauseRequested = false
        interrupting = false
        // Early start: a prepare still running finishes first (it may be taking the picture); its walk is asked for below.
        if let preparing { await preparing.value }
        preparing = nil
        let early = prepared
        prepared = nil
        earlyPicture = nil
        // Media budget and site routes read the earlier goal as well.
        let context = earlier.map { "\($0.goal) \(goal)" } ?? goal
        runGoal = earlier.map { FollowUp.chained(earlier: $0.goal, goal: goal, limit: EarlierTask.goalLimit) } ?? goal
        // The done-only-when-playing check follows the earlier goal unless the new words ask to pause, stop or mute.
        let playbackGoal = FollowUp.playbackGoal(earlier: earlier?.goal, goal: goal)
        lastTask = nil
        lastMatched = nil
        lastSaved = nil
        runIsFollowUp = earlier != nil
        stepNames = []
        stepScreens = [:]
        taskStart = nil
        routeSteps = nil
        carriedFailures = 0
        planLimit = nil
        stepsRun = 0
        readText = false
        settleTimes = []
        stepTimings = []
        routeAllowed = false
        if config.effectiveBackend == .claude { meter.startTask() }
        // A goal about playing media gets a longer budget: stream sites throw overlays and pop-unders first.
        let maxSteps = agent?.maxSteps ?? max(1, MediaGoal.matches(context) ? config.maxMediaTaskSteps : config.maxTaskSteps)
        trail = TaskTrail(maxSteps: maxSteps)
        setPhase(.reading)   // before the first screen read, which can take a second or two
        ledger = TabLedger()
        markTaskTab = false
        atTaskStart = true
        observer.resetBrowserTokens()
        history = []
        lastSeen = nil
        var repeats = RepeatDetector(limit: 3)
        var askedAgainForMedia = false
        var badReplies = 0
        /// A step that said `done` with actions, waiting for the next reply to confirm it: its intent and readings.
        var claimed: (intent: String, actions: [Action], labels: [Int: UIElementInfo], readings: [String])?
        // Observe once. Settle first only when that walk just exposed a Chromium page tree (it fills in ~0.5 s
        // later); otherwise the screen is already what the user sees and the model is asked at once.
        _ = observer.didJustExpose()   // clear a flag left over from a walk after the previous task's last step
        _ = executor.takeReadings()
        _ = executor.takeFound()
        // The first observation decides the task's harness: agent-desktop when it could read the frontmost app,
        // else native for the whole task (the prompt and the local model's cached prefix must not flip mid-task).
        taskHarness = harness == nil ? .native : .agentDesktop
        harnessFallbackReason = nil
        if taskHarness == .agentDesktop, config.agentDesktopTrace, let harness {
            sessionID = await harness.startSession(name: "nohands-\(Int(Date().timeIntervalSince1970))")
        }
        var settleStart = beginSettle()
        // With early start, the walk it kept is served when nothing was notified since (NH-200's rule); else read again.
        var first = await observeTimed(mode: mode, reuse: early != nil)
        if taskHarness == .agentDesktop, !first.fromHarness {
            taskHarness = .native
            harnessFallbackReason = "agent-desktop could not read the frontmost app (no window, off screen or not permitted)"
            first.result.observation.harness = .native
        }
        if observer.didJustExpose() { first = (await settle(mode: mode, from: first), first.ms, first.fromHarness) }
        var (observation, labels) = first.result
        // What the misread name may stand for goes first in the list (NH-240), as a find's match does; badges that
        // are showing keep the numbers the user can see.
        if overlay.state.kindName == "labels" {
            runMisread = runMisread?.unlisted()
        } else {
            for element in (runMisread?.related ?? []).reversed() {
                (observation, labels) = ScreenObserver.pinned((observation, labels), found: element, limit: planLimit ?? observer.elementCap)
            }
        }
        if let early {
            let same = early.at.duration(to: .now) <= .milliseconds(NoticeLog.keptMaxAgeMs) && Settle.same(early.observation, observation)
            if same { earlyPicture = early.picture }
            PipelineLog.info("task: early start, screen \(same ? "unchanged" : "changed")\(earlyPicture != nil ? ", picture kept" : "")")
        }
        await annotateTabs(&observation)
        var settled = settleStart.duration(to: .now)
        // A saved route that fits this goal goes on every request as a hint; matching reads the in-memory list only.
        if let routes, earlier == nil {
            lastMatched = RouteMemory.match(goal: goal, currentHost: RouteMemory.host(of: observation.url), in: routes.routes)
        }
        taskStart = observation
        // Teach mode (plan U2) points and waits, which only the agent harness's conversation does: it never runs as an
        // ordinary task, which would do the steps instead of showing them.
        let teaching = TeachRequest.topic(goal) != nil
        if teaching {
            let conversation = agent != nil && resolver.conversation != nil
                && LoopChooser.useConversation(loop: config.taskLoop, backend: config.effectiveBackend, hasTransport: true,
                                               rejections: conversationLedger.rejections)
            guard conversation else { return await finish(.failed(TeachRequest.needsAgentLine)) }
        }

        // A saved route that matches the goal exactly runs first, without the model (NH-213); on a miss the loop below
        // (or the conversation) goes on from the current screen with the replayed steps in History.
        var startStep = 0
        if !teaching, let match = routeToReplay(goal: goal, observation: observation, earlier: earlier, maxSteps: maxSteps) {
            switch await runReplay(match, goal: goal, mode: mode, playbackGoal: playbackGoal, observation: observation,
                                   labels: labels, settled: settled) {
            case .ended(let outcome):
                if replayOnly { localReplay = .ended(outcome) }
                return outcome
            case .handOver(let used, _) where replayOnly:
                // The local path (plan L9) asks no model: the replay stops here and the router takes the request.
                localReplay = .handedOver(steps: used)
                executor.releaseAll()
                return await endReplayOnly()
            case .handOver(let used, let screen):
                startStep = used
                (observation, labels) = screen
                settled = .zero
            }
        }
        // `replayRoute` with no route that fits this screen: nothing ran, and no model is asked.
        if replayOnly { return await endReplayOnly() }

        // On the Claude backend the task runs as one conversation (NH-206); a request the API calls malformed hands
        // the rest of the task to the loop below, from the current screen and step.
        if let transport = resolver.conversation,
           LoopChooser.useConversation(loop: config.taskLoop, backend: config.effectiveBackend, hasTransport: true,
                                       rejections: conversationLedger.rejections) {
            switch await runConversation(transport, goal: goal, mode: mode, earlier: earlier, maxSteps: maxSteps,
                                         playbackGoal: playbackGoal, observation: observation, labels: labels, settled: settled,
                                         startStep: startStep, teach: teaching) {
            case .ended(let outcome): return outcome
            case .fallBack where teaching: return await finish(.failed(TeachRequest.needsAgentLine))
            case .fallBack(let used, let screen):
                startStep = used
                (observation, labels) = screen
                settled = .zero
            }
        }

        // A goal that looks multi-step may get a plan the model writes once; code then runs and checks it, and the
        // loop below takes over on any miss. Every step still goes through the guards below.
        var engine: PlanEngine?
        // Not on the agent harness (plan A4): a capable model needs no plan written for it, and the call costs a turn.
        if agent == nil, startStep == 0, history.isEmpty, earlier == nil, PlanGate.mayPlan(goal: goal) {
            setPhase(.planning)
            if let plan = await askForPlan(goal) {
                engine = PlanEngine(plan: plan)
                planLimit = TaskPlan.observedElements
            }
            if isCancelled { return await finish(.stopped) }
        }

        var n = startStep
        steps: while true {
            n += 1
            // A `done` claimed on the last step still gets its one confirm call.
            if n > maxSteps && claimed == nil { break }
            if isCancelled { return await finish(.stopped) }
            if let line = dailyCapLine() { return await finish(.failed(line)) }
            let observeMs = observedMs
            var modelMs = 0
            var actMs = 0
            var planned: IntentStep?
            if engine != nil {
                // A failed step (the executor, a guard, "not playing yet") ends the plan; the model sees that failure.
                if history.last?.failure == nil {
                    switch engine!.next(observation, frames: labels.mapValues(\.frame)) {
                    case .step(let s): planned = s
                    case .finish(let line): planned = IntentStep(intent: line, status: .done, actions: [])
                    case .handOver(let reason):
                        if let last = history.indices.last { history[last].failure = reason }
                    }
                }
                if planned == nil {
                    engine = nil
                    endPlan(&observation, &labels)
                }
            }
            lastSeen = observation
            var request = StepRequest(goal: goal, step: min(n, maxSteps), maxSteps: maxSteps, history: history,
                                      observation: observation, earlier: earlier, pastRoute: lastMatched, recent: runRecent,
                                      misread: runMisread)
            var step: IntentStep
            if let planned {
                step = planned
            } else {
                let asked = now()
                // A picture of the focused window, only where the accessibility tree has just failed the model.
                if screenshots != nil,
                   VisionTrigger.wantsPicture(lastFailure: history.last?.failure, lastActions: history.last?.actions ?? []) {
                    request.vision = await pictureInput(for: observation, step: n)
                    if isCancelled { return await finish(.stopped) }
                }
                while true {
                    setPhase(.thinking)
                    switch await resolveCancellable(request, step: n) {
                    case .step(let s): step = s
                    case .end(let outcome): return await finish(isCancelled ? .stopped : outcome)
                    case .rejected(let intent, let reason):
                        // Nothing of the reply runs; the model reads why on the next step, on the same screen.
                        badReplies += 1
                        if badReplies >= Self.maxBadReplies { return await finish(.failed(PipelineText.didntCatch)) }
                        if n >= maxSteps { return await finish(.stuck(Self.stepLimit)) }
                        let failure = Self.badReply + reason
                        let shown = Self.clipped(intent.isEmpty ? "step \(n)" : intent, to: Self.questionLimit)
                        // The reason quotes the model's kind name: private.
                        PipelineLog.info("task: step \(n) reply not run", detail: reason)
                        onStatus?(.running("step \(n) · \(shown) ✗ \(failure)"))
                        trail.begin(number: n, intent: shown)
                        trail.end(number: n, failure: failure)
                        onTrail?(trail)
                        record(StepRecord(intent: intent, actions: [], failure: failure))
                        // Nothing ran and the screen was not read again: the next step waited for nothing.
                        settled = .zero
                        observedMs = 0
                        continue steps
                    }
                    // Stuck without a picture: look once and ask again at the same step (nothing ran, so no step is used).
                    guard step.status == .stuck, request.vision == nil, screenshots != nil, observation.surface == nil else { break }
                    let picture = await pictureInput(for: observation, step: n)
                    if isCancelled { return await finish(.stopped) }
                    if case .unavailable(let why) = picture { return await finish(.stuck("\(step.intent) (\(why))")) }
                    request.vision = picture
                }
                badReplies = 0
                modelMs = Self.ms(asked.duration(to: now()))
            }
            // A typed web address is opened instead, before anything records the step: History, repeat detection and
            // the task-tab mark all see the `open_url` that runs.
            step.actions = TypedAddressGuard.rewrite(step.actions, goal: goal)
            // The reply right after a claimed `done`: `done` with no actions confirms it, and so does `done` repeating the
            // claimed actions on the same targets (every label they use has the same title and role on this screen),
            // which are not run a second time (they may have sent a message); anything else refutes it and runs as an
            // ordinary step. On the extra call past the cap only a confirmation ends well.
            let confirming = claimed
            claimed = nil
            if let confirming, step.status == .done, !step.actions.isEmpty, step.actions == confirming.actions,
               Self.sameLabels(step.actions, old: confirming.labels, fresh: labels, overlay: overlay.state) {
                step.actions = []
            }
            let confirms = step.status == .done && step.actions.isEmpty
            if n > maxSteps, !confirms { return await finish(.stuck(Self.stepLimit)) }
            switch step.status {
            // An `ignore` after earlier steps already acted is the model giving up mid-task, not chatter.
            case .ignore: return await finish(.ignored, hud: n > 1 ? Self.stoppedHUD(step.intent) : nil)
            case .stuck: return await finish(.stuck(step.intent))
            case .ask:
                // The model needs the user to choose: nothing runs, and the next thing said is the answer.
                // An `ask` has no actions, so it is not fed to the repeat detector.
                let question = Self.clipped(step.intent, to: Self.questionLimit)
                if isCancelled { return await finish(.stopped) }
                onStatus?(.running("step \(n) · ? \(question)"))
                onPrompt?(.question(question))
                trail.begin(number: n, intent: question)
                trail.phase = .reading
                onTrail?(trail)
                let reply = await awaitAnswer(.question, timeout: Self.answerTimeout)
                if isCancelled { return await finish(.stopped) }
                guard let said = reply?.trimmingCharacters(in: .whitespacesAndNewlines), !said.isEmpty else {
                    return await finish(.stuck(Self.noAnswer))
                }
                stepsRun = n
                trail.end(number: n, failure: nil)
                onTrail?(trail)
                record(StepRecord(intent: question, actions: [], userAnswer: String(said.prefix(Self.answerLimit))))
                if n < maxSteps {
                    settleStart = beginSettle()
                    (observation, labels) = await settle(mode: mode)
                    if !isCancelled { await annotateTabs(&observation) }
                    settled = settleStart.duration(to: .now)
                }
                continue
            case .continue, .done:
                if let loop = repeats.record(step.actions) {
                    return await finish(.stuck(loop == .same ? Self.repeating : Self.alternating))
                }
            }

            if isCancelled { return await finish(.stopped) }
            onStatus?(.running("step \(n) · \(step.intent)"))
            trail.begin(number: n, intent: step.intent, actions: step.actions)
            trail.phase = .acting
            onTrail?(trail)
            // The guards and the executor (`act`). The name each label has on this screen, for a saved route (the numbers mean nothing on a later screen).
            let titles = routes == nil ? [:] : labels.mapValues(\.title)
            // What each label the step uses is called on this screen, for History.
            let targets = Self.targets(step.actions, labels: labels, overlay: overlay.state)
            let failure: String?
            switch await act(step.actions, n: n, intent: step.intent, goal: goal, mode: mode, labels: labels,
                             observation: observation, picture: request.vision, pointsNeedPicture: screenshots != nil) {
            case .end(let outcome, let hud): return await finish(outcome, hud: hud)
            case .acted(let f, let ms): failure = f; actMs = ms
            }
            stepsRun = n
            // A step cut short by stop stays running, so the panel shows it as stopped, not failed.
            if failure != ActionExecutor.cancelled {
                trail.end(number: n, failure: failure)
                trail.phase = .reading   // the settle and the next look at the screen
                onTrail?(trail)
            }
            settleTimes.append(Self.ms(settled))
            let timing = StepTiming(observeMs: observeMs, modelMs: modelMs, actMs: actMs, settleMs: Self.ms(settled))
            stepTimings.append(timing)
            PipelineLog.info("task: step \(n) \(timing.line)")
            onStep?(n, step, settled, failure)
            if let failure, failure != ActionExecutor.cancelled { onStatus?(.running("step \(n) · \(step.intent) ✗ \(failure)")) }
            if isCancelled { return await finish(.stopped) }
            // A `done` whose actions failed did not achieve the goal: record the failure and let the model react
            // (repeat detection above covers both `continue` and `done`, so a stubborn failing batch ends as stuck).
            let readings = executor.takeReadings()
            let found = executor.takeFound()
            let acted = observation
            if step.status == .done && failure == nil {
                let verdict = DoneCheck.verdict(actions: step.actions, confirmEnabled: config.confirmDone)
                if verdict == .confirm {
                    // Said done with actions: read the screen they left and ask once more before believing it.
                    record(StepRecord(intent: step.intent, actions: step.actions, targets: targets, claimedDone: true), names: titles)
                    claimed = (step.intent, step.actions, labels, readings)
                    settleStart = beginSettle()
                    (observation, labels) = await settle(mode: mode, readings: readings, after: step.actions, found: found)
                    if !isCancelled { await annotateTabs(&observation) }
                    settled = settleStart.duration(to: .now)
                    markScreenChange(from: acted, to: observation)
                    continue steps
                }
                routeAllowed = verdict == .accept(saveRoute: true)
                // A confirmation ends on the claimed step's words and what it read.
                let intent = confirms ? confirming?.intent ?? step.intent : step.intent
                let shownReadings = readings.isEmpty ? confirming?.readings ?? [] : readings
                let finished = TaskOutcome.done(intent)
                let hud = shownReadings.first.map { "\(intent) — \($0.prefix(80))" }
                // The kept history ends with this step, so a follow-up sees what was clicked last.
                let doneRecord = StepRecord(intent: step.intent, actions: step.actions, targets: targets)
                guard MediaSignal.wantsPlayback(goal: playbackGoal) else { record(doneRecord, names: titles); return await finish(finished, hud: hud) }
                // A goal to play something is done when it plays, not when the page loaded: look once more at the
                // screen after this step's actions. A visible Play button sends the model round once more.
                settleStart = beginSettle()
                (observation, labels) = await settle(mode: mode, readings: readings, found: found)
                settled = settleStart.duration(to: .now)
                lastSeen = observation
                if isCancelled { return await finish(.stopped) }
                guard observation.media == .paused else { record(doneRecord, names: titles); return await finish(finished, hud: hud) }
                record(StepRecord(intent: step.intent, actions: step.actions, failure: Self.notPlaying, targets: targets), names: titles)
                if askedAgainForMedia || n >= maxSteps { return await finish(.stuck(Self.notPlaying)) }
                askedAgainForMedia = true
                continue
            }
            record(StepRecord(intent: step.intent, actions: step.actions, failure: failure, targets: targets), names: titles)
            if n < maxSteps {
                settleStart = beginSettle()
                (observation, labels) = await settle(mode: mode, readings: readings, after: step.actions, found: found)
                if !isCancelled { await annotateTabs(&observation) }
                settled = settleStart.duration(to: .now)
                markScreenChange(from: acted, to: observation)
            }
        }
        return await finish(.stuck(Self.stepLimit))
    }

    /// What running one batch of actions through the guards came to: it ran (or a guard refused it, `failure` set),
    /// or the task ends (a stop, or a spoken yes that never came).
    enum ActResult { case acted(failure: String?, ms: Int), end(TaskOutcome, hud: String?) }

    /// The guards and the executor, shared by both loops (NH-206). Code-level guard: never close a tab/window or quit
    /// an app the goal did not ask to close or quit. A blocked batch runs nothing and comes back as a failure so the
    /// model can react. With a picture, a point is in the picture's pixels: it is mapped to the screen, and nothing
    /// runs if it is outside the picture or the photographed window has since moved. A click by name is pointed at the
    /// element list the model read, when `bindNames` (the step's first action, or the conversation turn's first call).
    /// `pointsNeedPicture`: a point is only ever in a picture's pixels, so without one it is refused instead of being
    /// read as a raw screen point. A press at a point is hit-tested before anything runs (`PointClickGuard`): a window or
    /// tab control the goal did not ask for refuses the batch, and a guarded title joins the spoken yes.
    func act(_ stepActions: [Action], n: Int, intent: String, goal: String, mode: Mode, labels: [Int: UIElementInfo],
             observation: ScreenObservation, picture: VisionInput?, pointsNeedPicture: Bool, bindNames: Bool = true) async -> ActResult {
        var actions = bindNames ? ElementNames.bind(stepActions, labels: labels, menuBarTitles: observation.menuBarTitles, goal: goal)
            : stepActions
        var pointFailure: String?
        if case .image(let shot)? = picture, ScreenshotGeometry.holdsPoint(actions) {
            switch ScreenshotGeometry.mapPoints(actions, shot: shot) {
            case .refused(let why): pointFailure = why
            case .mapped(let mapped):
                let front = observer.frontWindow()
                let displays = shot.wholeDisplay ? LiveFrameEncoder.displays().map(\.frame) : []
                if ScreenshotGeometry.stillShown(shot, frontApp: front.app, frontFrame: front.frame, displays: displays) {
                    actions = mapped
                } else {
                    pointFailure = ActionExecutor.elementChanged
                }
            }
        }
        if pointFailure == nil, pointsNeedPicture, ScreenshotGeometry.holdsPoint(actions), !hasImage(picture) {
            pointFailure = ScreenshotGeometry.needsPictureReason
        }
        if let pointFailure { return .acted(failure: pointFailure, ms: 0) }
        if let blocked = ShortcutGuard.blocked(actions, goal: goal)
            ?? PointClickGuard.windowActionBlocked(actions, goal: goal)
            ?? TabGuard.blocked(actions, listing: observation.tabs, goal: goal)
            ?? MenuBarGuard.blocked(actions, labels: labels, menuBarTitles: observation.menuBarTitles, goal: goal,
                                    badgesShowing: observation.overlay == "labels") { return .acted(failure: blocked, ms: 0) }
        // An irreversible button the request did not name waits for a spoken yes; anything else, silence or a stop
        // ends the task before the batch runs. The screen can change during the wait, so after a yes it is read
        // again: the batch runs on the fresh labels only when the ones it uses are unchanged.
        var runLabels = labels
        var confirmed = Set<String>()
        let pointer = executor.input.currentMouseLocation()
        let points = pointVerdict(actions, labels: labels, goal: goal, pointer: pointer)
        if case .refuse(let why) = points { return .acted(failure: why, ms: 0) }
        if let verb = Self.joined(IrreversibleGuard.held(actions, labels: labels, goal: goal, overlay: overlay.state, cursor: pointer,
                                                         app: frontmostBundleID(), packs: packs), points) {
            onStatus?(.running("step \(n) · say yes to \(verb)"))
            onPrompt?(.confirm(verb: verb))
            let reply = await awaitAnswer(.confirm, timeout: Self.answerTimeout)
            if isCancelled { return .end(.stopped, hud: nil) }
            guard let reply, ConfirmAnswer.isYes(reply, attention: config.attentionGate) else {
                return .end(.stopped, hud: "stopped: \(verb) not confirmed")
            }
            confirmed = Set(verb.components(separatedBy: " and "))
            onStatus?(.running("step \(n) · \(intent)"))
            let read = await observeTimed(mode: mode).result
            let fresh = turnNumbering?(read.observation, read.labels) ?? read.labels
            if isCancelled { return .end(.stopped, hud: nil) }
            // Only the verbs just confirmed may be on the new screen's buttons; a new one is asked about next step.
            let freshPoints = pointVerdict(actions, labels: fresh, goal: goal, pointer: pointer)
            if case .refuse = freshPoints { return .acted(failure: ActionExecutor.elementChanged, ms: 0) }
            let again = Self.joined(IrreversibleGuard.held(actions, labels: fresh, goal: goal, overlay: overlay.state, cursor: pointer,
                                                           app: frontmostBundleID(), packs: packs), freshPoints)
            let asked = Set((again ?? "").components(separatedBy: " and ")).subtracting([""])
            guard Self.sameLabels(actions, old: labels, fresh: fresh, overlay: overlay.state), asked.isSubset(of: confirmed) else {
                return .acted(failure: ActionExecutor.elementChanged, ms: 0)
            }
            runLabels = fresh
        }
        let shown = overlay.state
        if actions.contains(where: \.readsText) { readText = true }
        // The user sees what is about to be acted on (NH-227); the outline fades by itself and adds no wait.
        if let outliner = overlay as? any TargetOutlining {
            for n in Self.labelNumbers(actions, overlay: shown).sorted() { if let e = runLabels[n] { outliner.outline(e.frame) } }
        }
        // Each press reads the live title of what it lands on and refuses a guarded one nobody confirmed.
        // The user took over during the checks above: nothing more acts until they say continue (NH-227).
        if pauseRequested, inConversation { return .acted(failure: Self.cutOffByUser, ms: 0) }
        executor.pressGuard = PressGuard(goal: goal, confirmed: confirmed)
        let acting = now()
        skillDeclined = false
        let failure = await executeCancellable(actions, labels: runLabels, tabs: observation.tabs)
        let ms = Self.ms(acting.duration(to: now()))
        executor.pressGuard = nil
        if skillDeclined { return .end(.stopped, hud: isCancelled ? nil : failure) }
        // Only a batch that ran clean left the task's page in front; a failed one may not have navigated.
        if failure == nil, stepActions.contains(where: Self.navigates) { markTaskTab = true }
        // Badges or a grid are only valid for the screen they were drawn on: once a batch has acted, hide them so the
        // next observation walks the screen afresh (a `.label` click leaves them up, and the badge map would otherwise
        // be reused). One this batch just drew (e.g. "show numbers") stays, and a batch with no actions (or only
        // `look`) changed nothing.
        if !stepActions.isEmpty && !stepActions.allSatisfy({ $0 == .look }) && shown != .none && overlay.state == shown { overlay.hide() }
        return .acted(failure: failure, ms: ms)
    }

    /// The point-click rule on every press the batch makes (`IrreversibleGuard.pressTargets`): points hit-tested now,
    /// known elements judged as the executor judges them at press time (NH-222).
    func pointVerdict(_ actions: [Action], labels: [Int: UIElementInfo], goal: String, pointer: CGPoint?) -> PointClickGuard.Verdict {
        let targets = IrreversibleGuard.pressTargets(actions, labels: labels, overlay: overlay.state, cursor: pointer)
        guard !targets.isEmpty else { return .run }
        let ax = executor.ax
        let hits = targets.map { PointClickGuard.hits(known: $0.element, at: $0.point, hitTest: ax.hitTest(at:)) }
        return PointClickGuard.verdict(hits, goal: goal, pointLike: true)
    }

    /// The verbs to say yes to: the guard's, then the point rule's asks, without repeats; nil when neither asks.
    static func joined(_ held: String?, _ points: PointClickGuard.Verdict) -> String? {
        var verbs = (held ?? "").components(separatedBy: " and ").filter { !$0.isEmpty }
        if case .ask(let more) = points {
            for verb in more.components(separatedBy: " and ") where !verbs.contains(verb) { verbs.append(verb) }
        }
        return verbs.isEmpty ? nil : verbs.joined(separator: " and ")
    }

    /// Whether every label number `actions` use still has the same title and role on `fresh` as on `old`. A grid cell
    /// (`numbered` while a grid is shown) names a place, not a label.
    static func sameLabels(_ actions: [Action], old: [Int: UIElementInfo], fresh: [Int: UIElementInfo], overlay: OverlayState) -> Bool {
        labelNumbers(actions, overlay: overlay).allSatisfy { n in
            guard let a = old[n], let b = fresh[n] else { return old[n] == nil && fresh[n] == nil }
            return a.title == b.title && a.role == b.role
        }
    }

    /// The label numbers `actions` use (`LabelUse.numbers`).
    static func labelNumbers(_ actions: [Action], overlay: OverlayState) -> Set<Int> { LabelUse.numbers(actions, overlay: overlay) }

    /// The title and role on this screen of each label `actions` use, for History (NH-194).
    static func targets(_ actions: [Action], labels: [Int: UIElementInfo], overlay: OverlayState) -> [Int: TargetName] {
        var names: [Int: TargetName] = [:]
        for n in labelNumbers(actions, overlay: overlay) {
            if let e = labels[n] { names[n] = TargetName(title: e.title, role: e.role) }
        }
        return names
    }

    /// Records on the last History step whether the screen it left differs from the one it acted on.
    func markScreenChange(from acted: ScreenObservation, to now: ScreenObservation) {
        guard !isCancelled, let last = history.indices.last else { return }
        history[last].screenChanged = !Settle.same(acted, now)
        if routes != nil { stepScreens[last] = RouteScreens(before: acted, after: now) }
    }

    /// Starts timing a settle: clears the observation time and takes the overlays the last step left open.
    func beginSettle() -> ContinuousClock.Instant {
        observedMs = 0
        pendingSurfaces = harness?.takeOpenSurfaces() ?? []
        return ContinuousClock.now
    }

    nonisolated static func ms(_ d: Duration) -> Int { Int(d / .milliseconds(1)) }

    /// The model call's own deadline, which sizes the retry budget.
    var callDeadline: Duration {
        .milliseconds(config.effectiveBackend == .local ? config.localLlmDeadlineMs : config.llmDeadlineMs)
    }

    /// Adds a step to `history`; `names` are the label titles on its screen (see `stepNames`).
    func record(_ step: StepRecord, names: [Int: String] = [:]) {
        history.append(step)
        stepNames.append(names)
    }

    /// Saves the task as a route when it ended `done` after at least `RouteMemory.minSteps` clean steps; a follow-up
    /// saves nothing. The store writes in the background, so this never waits for or fails the task.
    func saveRoute() {
        guard let routes, !runIsFollowUp else { return }
        guard var route = RouteMemory.route(goal: runGoal, url: lastSeen?.url, history: history, names: stepNames,
                                            savedAt: Date()) else { return }
        // The same task compiled to replay without the model (NH-213), when it can be.
        if let start = taskStart,
           var compiled = RouteCompiler.compile(goal: runGoal, history: history, screens: stepScreens, start: start) {
            compiled.failures = carriedFailures
            route.compiled = compiled
        }
        routes.save(route)
        lastSaved = route
    }

    /// The routes "forget that route" drops: the one this task was hinted with and the one it saved. Cleared by the call.
    func takeRoutesToForget() -> [Route] {
        defer { lastMatched = nil; lastSaved = nil }
        return [lastMatched, lastSaved].compactMap { $0 }
    }

    /// Asks the resolver for a plan and keeps it only if it passes `TaskPlan.validated`. Any error, including an
    /// outage, means no plan: the loop's first call then reports a real outage. A cancel is seen by the caller.
    private func askForPlan(_ goal: String) async -> TaskPlan? {
        let resolver = self.resolver
        var plan: TaskPlan?
        await runCancellable { plan = (try? await resolver.plan(goal: goal)) ?? nil }
        return isCancelled ? nil : plan?.validated(goal: goal)
    }

    /// The plan is over: reads go back to the normal cap, and the observation the model is about to see is cut to it.
    private func endPlan(_ observation: inout ScreenObservation, _ labels: inout [Int: UIElementInfo]) {
        planLimit = nil
        let cap = observer.elementCap
        guard observation.elements.count > cap else { return }
        observation.elements = Array(observation.elements.prefix(cap))
        let kept = Set(observation.elements.map(\.number))
        labels = labels.filter { kept.contains($0.key) }
    }

    /// Steps that open or load a page in the browser: the tab they leave in front is the task's.
    nonisolated static func navigates(_ action: Action) -> Bool {
        switch action {
        case .openURL, .search, .searchSite: true
        default: false
        }
    }

    /// Turns the browser windows the observer read into the numbered `Tabs:` list. The first time a browser is seen
    /// in front its tabs become the user's; a window-less browser (a cold launch) waits for its first window.
    ///
    /// A browser first seen late (not in front at the task's first observation) may still be listing its windows and
    /// tabs one at a time, as a cold launch or session restore does. It is read once more after a short pause and
    /// the union of the two reads is the baseline; no step runs in between, so nothing the task opened is in it.
    func annotateTabs(_ observation: inout ScreenObservation) async {
        // Only the task's first observation shows the browser the user had in front; any other is a late arrival.
        let atStart = atTaskStart
        atTaskStart = false
        // The task's tab is marked at the first observation after the navigation; if that is not a browser, the page
        // went elsewhere and a later browser's front tab is not the task's.
        guard var windows = observation.browserWindows else { observation.tabs = nil; markTaskTab = false; return }
        guard !windows.isEmpty else { observation.tabs = nil; return }
        // Keyed on the app the windows were read from, not the one named at the start of the observation.
        let app = observation.browserApp ?? observation.app
        var seenFirst: [BrowserWindow] = []
        if !atStart, !ledger.hasBaseline(app: app) {
            await sleep(Self.lateBrowserPause)
            let observer = self.observer
            let read = await Task.detached { () -> (app: String, windows: [BrowserWindow])? in observer.browserWindows() }.value
            if let again = read, again.app == app, !again.windows.isEmpty {
                seenFirst = windows
                windows = again.windows
            }
        }
        ledger.baseline(app: app, windows: windows, alsoSeen: seenFirst)
        executor.sawTabs(windows)   // a tab the task opens is "the new tab" for the next command (NH-235)
        if markTaskTab { ledger.markTaskTab(app: app, windows: windows); markTaskTab = false }
        observation.tabs = ledger.listing(app: app, windows: windows)
    }

    /// The pause before the second read of a browser first seen late.
    private static let lateBrowserPause: Duration = .milliseconds(300)

    typealias Observed = (observation: ScreenObservation, labels: [Int: UIElementInfo])

    /// Waits for the screen after a step, as long as what the step did calls for (`SettlePolicy`), never longer than
    /// `settleMs` of wall time. `none` observes once, `oneLook` sleeps 300 ms and observes once, and `full` observes
    /// until two consecutive observations are the same (after at least 300 ms) or a value that keeps ticking is the
    /// only difference. Elapsed time is the injected sleeps plus the measured wall time of each observation, so
    /// tests with instant fakes run instantly. `settleMs == 0` observes once with no sleep, for every policy.
    /// `actions` is the step just run; nil (the first step's Chromium exposure, the playback check) polls as `full`.
    /// `first` is an observation just taken (counted from its own duration) instead of a fresh one.
    /// With a screen watcher, `oneLook` and `full` after a step settle from the app's notices instead
    /// (`settleOnNotices`), and a single observation may be the kept walk when nothing was notified since (NH-200).
    func settle(mode: Mode, from first: (result: Observed, ms: Int, fromHarness: Bool)? = nil, readings: [String] = [],
                after actions: [Action]? = nil, found: UIElementInfo? = nil) async -> Observed {
        let limit = max(0, config.settleMs)
        let policy = actions.map(SettlePolicy.for) ?? .full
        if limit == 0 || policy == .none {
            if let first { return first.result }
            return await observeTimed(mode: mode, readings: readings, found: found, reuse: policy == .none).result
        }
        // A one-look step waited 300 ms before: an app that keeps notifying (a playing video's clock) must not hold
        // it to the whole `settleMs`.
        let noticeLimit = policy == .oneLook ? min(limit, Self.minSettleMs + config.settleQuietMs) : limit
        if first == nil, let actions,
           let settled = await settleOnNotices(mode: mode, readings: readings, actions: actions, found: found,
                                               limit: noticeLimit) {
            return settled
        }
        if policy == .oneLook {
            await sleep(.milliseconds(min(Self.minSettleMs, limit)))
            return await observeTimed(mode: mode, readings: readings, found: found).result
        }
        var elapsed = 0
        var windowWait: WindowWait?
        if first == nil, let actions, let wait = await waitForNewWindow(after: actions, limit: limit) {
            windowWait = wait
            elapsed = wait.ms
            // A stop during the wait: the caller ends the task, so skip the observation nobody will read.
            if isCancelled { return (ScreenObservation(app: "", mode: mode), [:]) }
        }
        let taken: (result: Observed, ms: Int, fromHarness: Bool)
        if let first { taken = first } else { taken = await observeTimed(mode: mode, readings: readings, found: found) }
        elapsed += taken.ms
        var current = taken.result
        if let windowWait, windowWait.delivered, windowWait.appOnly { return current }
        var watch = SettleWatch()
        _ = watch.feed(current.observation)
        while elapsed < limit, !isCancelled {
            let step = min(Self.pollInterval, limit - elapsed)
            await sleep(.milliseconds(step))
            elapsed += step
            let next = await observeTimed(mode: mode, readings: readings, found: found)
            elapsed += next.ms
            current = next.result
            if watch.feed(current.observation) && elapsed >= Self.minSettleMs { break }
        }
        return current
    }

    /// Settles a step from the app's Accessibility notices (NH-200): reads once they have been quiet for
    /// `settleQuietMs`, or after `NoticeSettle.defaultGraceMs` with none ("nothing changed", which may serve the kept
    /// walk), never later than `limit`. Nil, and the caller polls, when there is no watcher, the key is 0, the
    /// subscription was only started now (another app, or a retry: the step's notices came before it), or the app
    /// has never sent a notice.
    private func settleOnNotices(mode: Mode, readings: [String], actions: [Action], found: UIElementInfo?,
                                 limit: Int) async -> Observed? {
        guard config.settleQuietMs > 0, let watcher = observer.watcher, !watcher.followFrontmost() else { return nil }
        let start = watcher.nowMs()
        // Notices count from the start of the step's action: those sent while it ran are its own, those from before
        // (a clock ticking while the model thought) are not.
        let ran = trail.steps.last?.startedAt.map { max(0, Int(Date().timeIntervalSince($0) * 1000)) } ?? 0
        let decide = NoticeSettle(quietMs: config.settleQuietMs, limitMs: limit)
        while !isCancelled {
            let log = watcher.log(), now = watcher.nowMs()
            switch decide.verdict(startMs: start, notices: log.times(since: start - ran), nowMs: now,
                                  appNotifies: log.notifies(log.pid)) {
            case .poll: return nil
            case .wait(let until): await sleep(.milliseconds(min(max(1, until - now), Self.pollInterval)))
            case .readNow: return await observeTimed(mode: mode, readings: readings, found: found).result
            case .nothingChanged:
                return await observeTimed(mode: mode, readings: readings, found: found,
                                          reuse: NoticeSettle.mayReuse(after: actions)).result
            }
        }
        // A stop during the wait: the caller ends the task, so skip the observation nobody will read.
        return (ScreenObservation(app: "", mode: mode), [:])
    }

    private struct WindowWait { var delivered: Bool; var appOnly: Bool; var ms: Int }

    /// After a step that opened a URL or an app, with agent-desktop and no window in the front app yet: blocks until
    /// agent-desktop sees a window open, for at most `limit` ms (the wait counts against `settleMs`). Nil when there
    /// is nothing to wait for, in which case the step just polls. A failed or timed-out wait never fails the step.
    /// The wait goes through `runCancellable`, so a spoken stop ends it.
    private func waitForNewWindow(after actions: [Action], limit: Int) async -> WindowWait? {
        guard taskHarness == .agentDesktop, let harness,
              actions.contains(where: { if case .openURL = $0 { true } else if case .openApp = $0 { true } else { false } })
        else { return nil }
        let front = observer.frontWindow()
        guard front.frame == nil, !front.app.isEmpty else { return nil }
        let appOnly = !actions.contains { if case .openURL = $0 { true } else { false } }
        let command = DesktopCommand.wait(.event, value: DesktopEvent.windowOpened.rawValue, app: front.app, ref: nil, timeoutMs: min(limit, Self.windowWaitMs))
        var result: HarnessActionResult = .failed("cancelled")
        let start = now()
        await runCancellable { result = await harness.act(command) }
        _ = harness.takeOpenSurfaces()   // the wait's own report must not reach the next step
        let ms = Int(start.duration(to: now()) / .milliseconds(1))
        if case .delivered = result { return WindowWait(delivered: true, appOnly: appOnly, ms: ms) }
        return WindowWait(delivered: false, appOnly: appOnly, ms: ms)
    }

    /// One observation, run off the main actor (an AX walk can take up to its budget, ~1-2 s on a busy page),
    /// and how long it took in milliseconds. The overlay state and screen rects are read here, on the main actor.
    /// `reuse` lets the native walk be the kept one (see `ScreenObserver.observe`); only `settle` asks for it.
    func observeTimed(mode: Mode, readings: [String] = [], found: UIElementInfo? = nil,
                      reuse: Bool = false) async -> (result: Observed, ms: Int, fromHarness: Bool) {
        let observer = self.observer
        let state = overlay.state
        let screens = observer.screenRects()
        let kind = taskHarness
        let surfaces = pendingSurfaces
        let limit = planLimit
        let start = now()
        let r = await Task.detached {
            await observer.observe(mode: mode, overlay: state, screens: screens, harnessKind: kind, readings: readings,
                                   surfaces: surfaces, limit: limit, found: found, reuse: reuse)
        }.value
        let ms = Self.ms(start.duration(to: now()))
        observedMs += ms
        var observation = r.observation
        // The front app's pack note (plan S8): data for the model, set on every look so it follows the app in front.
        observation.appNote = packs.note(for: frontmostBundleID())
        return ((observation, r.labels), ms, r.fromHarness)
    }

    /// The picture for this step, or why there is none; announces which on the prompt's row first.
    private func pictureInput(for observation: ScreenObservation, step n: Int) async -> VisionInput {
        let input = await vision(for: observation)
        switch input {
        case .image: onStatus?(.running("step \(n) · \(Self.looking)"))
        case .unavailable(let why): onStatus?(.running("step \(n) · \(why)"))
        }
        return input
    }

    private func vision(for observation: ScreenObservation) async -> VisionInput {
        // A single-window capture would leave the open menu or sheet out; the element list already shows it.
        if observation.surface != nil { return .unavailable("a menu or sheet is open") }
        var badges: [Int: UIElementInfo] = [:]
        if case .labels(let shown) = overlay.state { badges = shown }
        switch await captureCancellable(badges: badges) {
        case .image(let shot): return .image(shot)
        case .notGranted: return .unavailable("screen recording not granted")
        case .failed: return .unavailable("screen capture failed")
        }
    }

    /// Races the capture against the deadline and against `cancel()`. ScreenCaptureKit cannot be cancelled and can
    /// hang, so the loser is never awaited: whichever finishes first resumes the one continuation, and a later
    /// finisher finds the wait already ended. A capture that loses counts as `.failed`.
    func captureCancellable(badges: [Int: UIElementInfo], from source: (any ScreenshotProviding)? = nil,
                            maxSide: CGFloat? = nil) async -> ScreenshotResult {
        guard let provider = source ?? screenshots, !isCancelled else { return .failed }
        captureWaitID += 1
        let id = captureWaitID
        let deadline = captureDeadline
        let result = await withCheckedContinuation { (wait: CheckedContinuation<ScreenshotResult, Never>) in
            captureWait = wait
            Task { @MainActor [weak self] in
                let shot = if let maxSide { await provider.capture(badges: badges, maxSide: maxSide) } else { await provider.capture(badges: badges) }
                self?.endCaptureWait(id: id, with: shot)
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: deadline)
                self?.endCaptureWait(id: id, with: .failed)
            }
        }
        return isCancelled ? .failed : result
    }

    private func endCaptureWait(id: Int? = nil, with result: ScreenshotResult) {
        guard id == nil || id == captureWaitID, let wait = captureWait else { return }
        captureWait = nil
        wait.resume(returning: result)
    }

    /// Pauses the task until the user answers, `cancel()` is called or `timeout` passes (nil for the last two). The
    /// timeout runs on the injected `sleep`; its task is cancelled once the wait ends.
    func awaitAnswer(_ kind: AnswerKind, timeout: Duration) async -> String? {
        guard !isCancelled else { return nil }
        answerWaitID += 1
        let id = answerWaitID
        let sleep = self.sleep
        var timer: Task<Void, Never>?
        let reply = await withCheckedContinuation { (wait: CheckedContinuation<String?, Never>) in
            answerWait = wait
            awaitedAnswer = kind
            let line = spokenLine
            timer = Task { @MainActor [weak self] in
                await AnswerTimer.wait(timeout, line: line, sleep: sleep)
                self?.endAnswerWait(id: id, with: nil)
            }
        }
        timer?.cancel()
        return isCancelled ? nil : reply
    }

    func endAnswerWait(id: Int? = nil, with reply: String?) {
        guard id == nil || id == answerWaitID, let wait = answerWait else { return }
        answerWait = nil
        awaitedAnswer = nil
        wait.resume(returning: reply)
    }

    private enum Resolved { case step(IntentStep), end(TaskOutcome), rejected(intent: String, reason: String) }

    /// Asks the model for step `n`. A transient failure is asked again after the `RetryPolicy` wait, which `cancel()`
    /// cuts short; a reply that must not run comes back as `rejected`; anything else ends the task.
    private func resolveCancellable(_ request: StepRequest, step n: Int) async -> Resolved {
        let resolver = self.resolver
        let started = now()
        var retry = 0
        while true {
            var result: Result<IntentStep, any Error> = .failure(CancellationError())
            await runCancellable {
                do { result = .success(try await resolver.resolve(request)) } catch { result = .failure(error) }
            }
            if isCancelled { return .end(.stopped) }
            let error: IntentError
            switch result {
            case .success(let step): return .step(step)
            case .failure(let e as IntentError): error = e
            case .failure(is CancellationError): return .end(.stopped)
            case .failure: return .end(.failed("error"))
            }
            switch error {
            case .cancelled: return .end(.stopped)
            case .decode(.rejected(let intent, let reason)): return .rejected(intent: intent, reason: reason)
            case .decode(.truncated): return .rejected(intent: "", reason: Self.cutOff)
            default: break
            }
            retry += 1
            let failure = error.retryFailure
            let retryAfter = await resolver.takeRetryAfter()
            guard let wait = RetryPolicy.delay(for: failure, retry: retry, retryAfter: retryAfter,
                                               elapsed: started.duration(to: now()), deadline: callDeadline, jitter: random()) else {
                return .end(.failed(PipelineText.hud(for: error) ?? "error"))
            }
            PipelineLog.info("task: step \(n) retry \(retry) after \(Self.ms(wait))ms (\(failure.label))")
            onStatus?(.running("step \(n) · \(Self.retrying)"))
            let sleep = self.sleep
            await runCancellable { await sleep(wait) }
            if isCancelled { return .end(.stopped) }
        }
    }

    func executeCancellable(_ actions: [Action], labels: [Int: UIElementInfo], tabs: TabListing?) async -> String? {
        let executor = self.executor
        var failure: String?
        executing = true
        // A skill in the batch asks this task for its spoken yes or draft (`TaskRunner+Skills.swift`).
        executor.skillConsent = self
        defer { executing = false; executor.skillConsent = nil }
        await runCancellable { failure = await executor.execute(actions, labels: labels, tabs: tabs) }
        // Cut off by a takeover that pauses the task (not a stop): the next turn says so.
        if failure == ActionExecutor.cancelled, pauseRequested, !isCancelled { return Self.cutOffByUser }
        return failure
    }

    /// Runs `body` in a child task that `cancel()` (or cancelling the caller) cancels.
    func runCancellable(_ body: @escaping @MainActor () async -> Void) async {
        let task = Task { @MainActor in await body() }
        // A nested call (an action run while a conversation turn streams) hands `cancel()` back the outer task.
        let outer = inFlight
        inFlight = task
        defer { inFlight = outer }
        if cancelled { task.cancel() }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func hasImage(_ v: VisionInput?) -> Bool { if case .image? = v { return true } else { return false } }

    static func stoppedHUD(_ intent: String) -> String { intent.isEmpty ? PipelineText.stopped : "stopped: \(intent)" }

    /// What a follow-up sees of a run that ended `done`, `stuck` or `stopped`; nil for `ignored` and `failed`.
    nonisolated static func earlierTask(goal: String, history: [StepRecord], outcome: TaskOutcome, seen: ScreenObservation?) -> EarlierTask? {
        let result: String
        switch outcome {
        case .done(let text): result = "done: " + clipped(text, to: EarlierTask.resultLimit)
        case .stuck(let text): result = "stuck: " + clipped(text, to: EarlierTask.resultLimit)
        case .stopped: result = "stopped"
        case .ignored, .failed: return nil
        }
        return EarlierTask(goal: goal, history: history, result: result, endedApp: seen?.app ?? "",
                           endedWindow: seen?.windowTitle ?? "", endedURL: seen?.url)
    }

    /// The finish line as a prompt status: the outcome's kind, `text`, and how many steps ran.
    static func finalStatus(_ outcome: TaskOutcome, text: String, steps: Int) -> PromptStatus {
        let line = steps > 0 ? "\(text) (\(steps) step\(steps == 1 ? "" : "s"))" : text
        switch outcome {
        case .done: return .done(line)
        case .stuck, .failed: return .failed(line)
        case .stopped: return .stopped(line)
        case .ignored: return .ignored(line)
        }
    }

    /// `text` trimmed and cut to `limit` characters, the last one `…` when it was cut.
    nonisolated static func clipped(_ text: String, to limit: Int) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count <= limit ? t : String(t.prefix(limit - 1)) + "…"
    }

    /// Reports what the task is doing now. Until the first step starts the board row shows the same words.
    func setPhase(_ phase: TaskPhase) {
        guard trail.phase != phase else { return }
        trail.phase = phase
        onTrail?(trail)
        if trail.steps.isEmpty, let line = TaskPanelText.phaseLine(trail) { onStatus?(.running(line)) }
    }

    /// `hud` overrides the outcome's usual finish line.
    /// A `replayRoute` run that did not end the request: no final line (the router path goes on), the session closed.
    private func endReplayOnly() async -> TaskOutcome {
        observer.resetBrowserTokens()
        trail.phase = nil
        if let id = sessionID, let harness {
            sessionID = nil
            await Task { await harness.endSession(id) }.value
        }
        return .ignored
    }

    func finish(_ outcome: TaskOutcome, hud: String? = nil) async -> TaskOutcome {
        // Spec Safety: a held mouse button is released on any exit; a successful `done` keeps what it did.
        if case .done = outcome {} else { executor.releaseAll() }
        observer.resetBrowserTokens()
        planLimit = nil
        lastTask = Self.earlierTask(goal: runGoal, history: history, outcome: outcome, seen: lastSeen)
        if case .done = outcome, routeAllowed { saveRoute() }
        if case .stuck(let why) = outcome { trail.ending = why == Self.stepLimit ? .stepCap : .stuck }
        trail.phase = nil
        onTrail?(trail)
        onStatus?(Self.finalStatus(outcome, text: hud ?? PipelineText.hud(for: outcome), steps: stepsRun))
        // The HUD is already up; ending the traced session is quick bookkeeping.
        if let id = sessionID, let harness {
            sessionID = nil
            // A spoken "stop" cancels this task; a child task would inherit that and kill `session end` before it ran.
            await Task { await harness.endSession(id) }.value
        }
        return outcome
    }
}
