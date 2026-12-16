import Foundation
import AppKit
import os
import NoHandsCore

/// mic -> SpeechFrontEnd (pause tracker, VAD, assembler) -> (recognizer queue: partial, pause, early and full passes) -> ASR
/// -> MergeBuffer -> (transcript queue, never drops a stop) -> ModeMachine -> executor / resolver.
///
/// Audio, VAD and ASR run off the main actor. Everything that touches the executor, overlay or mode machine
/// runs in ONE main-actor consumer task, so utterances are executed strictly one after another.
/// A multi-step task (`TaskRunner`) runs in `activeTask` so the consumer stays responsive: while it runs, a stop
/// phrase cancels it and any other utterance is held (newest only) and handled inside `activeTask` after the task
/// ends — a task and a command never execute concurrently.
@MainActor public final class VoicePipeline {
    public var onStatus: ((Mode, String) -> Void)?
    /// Non-fatal notices (e.g. slow warm-up).
    public var onNotice: ((String) -> Void)?
    /// Errors worth a status-line entry and a Retry (e.g. permanent microphone failure, failed warm-up).
    public var onError: ((String) -> Void)?
    /// A grammar command ran without a failure; fired where it is recorded (the Setup Assistant ticks its try-it rows).
    public var onCommandRun: (([Action]) -> Void)?
    /// The Setup Assistant is open (plan F5): only its three try-it commands and a stop get past `process`; anything
    /// else is dropped before routing, so nothing is typed, pressed in its window or sent to a model.
    public var tryItOnly = false

    private struct Job: Sendable {
        /// The prompt's row on the board.
        var id: Int
        var transcript: String
        var trace: LatencyTrace
        /// The row is already on the board (the merge window showed the words as they were spoken).
        var shown = false
        /// NoHands was busy (a task ran, or it spoke) when the words closed: a near miss of a stop phrase is a stop,
        /// however long the utterance then waits behind another or on its speaker check (NH-231).
        var busy = false
        /// Typed in the command bar (plan U1) or heard.
        var source: EntrySource = .speech
        /// The words heard when the router chose this phrase for them (L2's repair of a misheard command): the row may
        /// teach a surer form of it (P3).
        var heard: String?
    }

    /// An utterance that routed to the LLM and runs as a task.
    private struct PendingTask {
        var id: Int
        var goal: String
        var transcript: String
        var trace: LatencyTrace
        /// Set for a rewrite of the selection: it waits on the model like a task, so it holds the task slot (a spoken
        /// stop cancels it and other speech waits) but needs no runner.
        var rewrite: RewriteInstruction?
        /// Set when the utterance named a macro: `goal` is its name and the steps run inside the same `activeTask`.
        var macro: Macro?
        /// Set for a fixed phrase marked as asking first: it waits in the task slot for a spoken yes (NH-149).
        var confirm: HeldPhrase?
        /// Set when the fast reading named something that is not there (NH-240): the model is told what was tried.
        var misread: Misread?
        /// Set for "forget everything" (plan S9): it waits in the task slot for a spoken yes.
        var memory: MemoryCommand?
        /// Typed in the command bar (plan U1) or heard: set by `process` from its job.
        var source: EntrySource = .speech
        /// The speculative router call on these same words (plan P1), for `runRouted` to use; cancelled otherwise.
        var flight: SpeculativeFlight?
        /// "dry run …" (NH-393): the model's first choice is shown, and nothing runs.
        var dryRun = false
    }

    let config: AppConfig
    /// The model the local router asks; tests replace it. Always the loopback Ollama runner (`ollamaBaseURL` keeps
    /// the loopback check), so no request leaves the Mac on the local backend.
    var routerModel: (AppConfig) -> any PromptRunning = { OllamaPromptRunner(config: $0) }
    /// The writer's model (L3); tests replace it. On the local backend the streaming loopback runner only.
    var writerModel: (AppConfig) -> (any PromptRunning)? = { PromptRunners.writer(config: $0) }
    /// The Claude resolver a hand-off (L6) runs on; tests replace it. Asked only after `ClaudeHandoff.decide` chose
    /// Claude, and `HandoffResolver` itself builds none unless `ModelRoute` allows it.
    var handoffResolver: (AppConfig) -> (any IntentResolving)? = { HandoffResolver.make(config: $0) }
    /// The writer's question about the recipient waits here for the next utterance (`busy` hands it over).
    let writerAnswer = SpokenAnswerWait()
    private let attention: AttentionGate
    private let transcriber: any Transcribing
    /// Acoustic scoring of short commands (NH-219), when `acousticScoring` is on.
    private var acoustic: AcousticRescorer?
    /// Names fixed by sound and the recipient word the recognizer was unsure of (plan P2); nil with the model off.
    private var nameRescorer: NameRescorer?
    /// The last request's unsure recipient word, for the router's `Unsure:` line; the words must still be in what is
    /// routed (`UnsureWord.line`), so a stale one says nothing.
    private let unsureWords = OSAllocatedUnfairLock<[UnsureWord]>(initialState: [])
    /// nil when there is no resolver (LLM off): such utterances only show a hint.
    /// A `var` so the app can change backend live (see `switchBackend`). While a task runs it stays the runner running
    /// it, so a stop phrase always reaches that runner; a new one waits in `pendingRunner`.
    private var runner: TaskRunner?
    /// The runner a switch asked for while a task was running; it takes over when the task loop is between runs.
    private var pendingRunner: TaskRunner?
    /// The last task a follow-up ("no, the other one") may refer to, and when it ended. Grammar commands leave it
    /// alone; a task that is not a follow-up, a mode change and a backend switch replace or clear it.
    private var lastTask: EarlierTask?
    private var lastTaskEnded = ContinuousClock.now
    /// The last few commands of any kind (NH-235), for the next model request. A pause and a backend switch clear it.
    private var recent = RecentMemory()
    /// What the next model request would be told was just done.
    var recentCommands: [RecentCommand] { recent.recalled(now: .now) }
    /// Bumped by `replaceRunner`; a task that started under another value must not keep its result as memory.
    private var runnerGeneration = 0
    private let harness: (any DesktopHarness)?
    let executor: ActionExecutor
    let overlay: any OverlayPresenting
    private let ax: any ElementProviding
    /// Where each command that ran is recorded for the View Logs window; nil records nothing.
    private let commandLog: CommandLogStore?
    /// Watches the commands the command log gets for corrections (NH-267); off unless `correctionLog`.
    private let corrections: CorrectionLogStore?
    /// Local memory (plan S9): the memory phrases, the writer's relations and preferences, and the lines a Claude
    /// conversation carries. Nil: the phrases say memory is off.
    let memory: MemoryStore?
    /// Saved routes (NH-46), handed to every runner this pipeline builds; "forget all routes" clears it.
    private let routes: (any RouteStoring)?
    /// Which model a task is attributed to in the log. The app sets it when it builds or switches the resolver.
    public var resolverKind: CommandLogEntry.Resolver = .claude

    private var modeMachine: ModeMachine
    /// Pause after a macro's grammar step, so an app the step opened can come forward. Tests set it to zero.
    var macroStepPause: Duration = .milliseconds(500)
    /// The app in front, read when a phrase is routed and again when a held phrase gets its yes. Tests set it.
    var frontmostBundleID: @MainActor () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    /// How long a held phrase waits for its yes. Tests shorten it.
    var confirmTimeout: Duration = ConfirmAnswer.timeout
    /// A held phrase waiting for its yes: `busy()` hands the next utterance to it.
    private struct ConfirmWait {
        var id: Int
        var wait: CheckedContinuation<ConfirmResult, Never>
    }
    private var confirmWait: ConfirmWait?
    private var confirmWaitID = 0
    /// A held phrase owns the next utterance from the moment its task starts, even before it reaches the wait.
    private var confirming = false
    /// A reply that came in before the wait began.
    private var confirmEarlyAnswer: ConfirmResult?
    private enum ConfirmResult { case yes, no, timeout, stopped }
    /// The grammar the merge window asks off the main actor. Behind a lock so a pack reload can swap it; the mode
    /// machine holds its own copy, swapped with it on the main actor.
    private let mergeGrammar: OSAllocatedUnfairLock<CommandGrammar>
    private var vad: VoiceActivity?
    private var mic: MicrophoneCapture?
    private var tasks: [Task<Void, Never>] = []
    private var consumer: Task<Void, Never>?
    /// Bumped by every stop(). start() compares it after its last await so a stop() requested while start()
    /// was suspended (VAD load, warm-up) wins and the mic is never started.
    private var stopGeneration = 0
    /// True between stop()/pause() and the next start(); a job in flight at that moment must not execute.
    private var stopped = false
    private var starting = false
    private var warmedUp = false
    /// The end-of-utterance model (NH-228): loaded once, in the background, the first time `start` wants it; nil inside
    /// until loaded, and for good if it can't load.
    private var endOfTurnSlot: OSAllocatedUnfairLock<BoundedDetector?>?
    private var llmOffShown = false
    private var lastTranscript = ""
    private var merge: MergeBuffer?
    /// Runs the current task and then any held job. Non-nil means busy. Kept after stop() until it ends so start()
    /// can await it.
    private var activeTask: Task<Void, Never>?
    /// The newest utterance heard while a task ran; handled after the task ends.
    private var heldJob: Job?
    /// A held job is replayed after the task only if it was spoken within this window.
    static let heldJobMaxAge: Duration = .seconds(60)
    /// Prompt rows are numbered in the order heard.
    private var nextPromptID = 0
    /// When a stop partial last stopped a task: the next utterance ends it, and is absorbed when it is that stop (heard
    /// within `fastStopWindow`); further partials are not acted on meanwhile.
    private var stoppedFromPartial: ContinuousClock.Instant?
    static let fastStopWindow: Duration = .seconds(5)
    private var fastStopActive: Bool { stoppedFromPartial.map { $0.duration(to: .now) < Self.fastStopWindow } ?? false }
    /// The row the merge window opened for words still being spoken; the job they become takes it over.
    private var listeningID: Int?
    /// The names a spoken command may close on early (NH-218).
    let knownTargets: KnownTargetSources
    private var appWatchers: [any NSObjectProtocol] = []
    /// NoHands is asleep because a `sleepInApps` app came to the front (NH-403); any other mode change clears it.
    private var sleptByRule = false
    /// The packs `setPacks` installed; handed to every runner, so their guarded chords reach the task's shortcut check.
    private var packs: PackSet = .builtIns

    /// A list of files a spoken "open file" found, waiting for a number (NH-58). It opens only from a grammar command
    /// with no task running, and any task, pause or other command closes it.
    private struct OpenPick {
        var pick: FilePick
        var text: String
        var timer: Task<Void, Never>
    }
    private var openPick: OpenPick?
    /// How long a file list waits for a pick. Tests shorten it.
    var pickTimeout: Duration = FilePick.timeout

    // MARK: - Spoken feedback (NH-60)

    /// What NoHands says out loud. Changed live by the menu (`setSpeakLevel`) and by a voice phrase.
    public private(set) var speakLevel: SpeakLevel
    /// Called when a voice phrase changed the level, so the app can save it and refresh the menu.
    public var onSpeakLevelChange: ((SpeakLevel) -> Void)?
    /// Builds the speaker on the first line said; nil builds the real one (tests give a fake).
    var speakerFactory: (@MainActor () -> any FeedbackSpeaking)?
    /// Created on the first line said at a level other than off, and dropped when the level goes back to off.
    private var speaker: (any FeedbackSpeaking)?
    /// Rows whose finish line has been said, so a row is spoken once.
    private var spokenRows: Set<Int> = []
    /// The line said before the current one, ended when it was replaced: a late echo of a question cut by the next line
    /// is still its echo (plan P5).
    private var earlierLine: SpokenLine?
    /// The words of the last question or confirm said aloud. While an answer is awaited, a few of its words heard over it
    /// are asked again, never taken as the answer (`SelfEcho.verdict`).
    private var spokenQuestion: String?
    /// The row note when words heard over a question could be its own echo.
    static let heardOverQuestion = "heard over the question: say it again"

    // MARK: - Speaker check (NH-220)

    /// Present only while a voice print is enrolled; without one nothing below runs.
    private var voiceGate: VoiceGate?
    /// The audio behind each transcript, recorded by the recognizer-job loop while the gate exists.
    let speakerTap = SpeakerTap()
    /// The embedding model, shared by every print set on this pipeline. The app shares its own; tests give a fake.
    public var speakerEmbedder: any SpeakerEmbedding = SpeakerEmbedder()

    /// Checks every finished utterance against `print` from now on (a stop always passes); nil turns the check off.
    public func setVoicePrint(_ print: VoicePrint?) {
        speakerTap.set(on: print != nil)
        voiceGate = print.map { VoiceGate(print: $0, embedder: speakerEmbedder, thresholds: config.speakerThresholds, tap: speakerTap) }
        if print != nil, let model = speakerEmbedder as? SpeakerEmbedder {
            Task { do { try await model.load() } catch { PipelineLog.warning("speaker model not loaded yet", detail: "\(error)") } }
        }
    }

    /// Another voice, or NoHands' own voice by sound, is dropped here (true): its row says so, the log line and the
    /// command log entry carry no words, and NoHands keeps talking.
    /// `row` is the listening row the merge window showed for these words, already taken off `listeningID` (so speech
    /// heard while the check runs gets its own row).
    private func voiceGateDrops(_ text: String, trace: LatencyTrace, row: Int?, busy: Bool) async -> Bool {
        guard let voiceGate else { return false }
        // A near-miss stop while busy is a stop here too: it never waits on audio work.
        let kind = attention.isStop(text, busy: busy) ? .stop
            : SpeakerRule.commandClass(text, mode: modeMachine.mode, grammar: mergeGrammar.withLock { $0 },
                                       attention: attention, macros: config.macros, frontmost: frontmostBundleID())
        guard case .drop(let reason) = await voiceGate.verdict(for: trace, kind: kind, speaker: speaker) else { return false }
        let note = reason == .ownVoice ? VoiceGate.ownVoiceText : VoiceGate.otherVoiceText
        overlay.report(row ?? newPromptID(), text: "", status: .ignored(note))
        PipelineLog.utterance(trace: trace, transcript: "", outcome: "ignore(\(note))", detail: "ignore(\(note))")
        if reason == .otherVoice {
            recordCommand(CommandLogEntry(date: Date(), phrase: "", resolver: .none, steps: [], outcome: .ignored(note), durationMs: 0))
        }
        return true
    }

    // MARK: - Pointer speed and overlay look (plan U3)

    /// The pointer speed and overlay look now in force.
    public private(set) var look = Look.standard
    /// Called when a voice phrase changed the look, so the app can save the keys `change` sets.
    public var onLookChange: ((Look, LookChange) -> Void)?

    /// A voice phrase changed the look: applied at once (a bare move's step, the glide, the badges and grid), shown on
    /// the HUD, and handed to the app to save.
    private func lookRequested(_ change: LookChange) {
        let old = look
        look = old.applying(change)
        if look.moveStepPx != old.moveStepPx {
            let step = look.moveStepPx
            let grammar = mergeGrammar.withLock { state -> CommandGrammar in
                state = state.with(moveStepPx: step)
                return state
            }
            modeMachine.use(grammar: grammar)
        }
        executor.pointerGlideMs = look.pointerGlideMs
        overlay.setLook(labelSize: look.labelSize, overlayOpacity: look.overlayOpacity)
        overlay.showHUD(look.line(after: change, from: old))
        if look != old { onLookChange?(look, change) }
    }

    /// Applies `level` from the next line on. Off cuts what is playing and drops the speaker.
    public func setSpeakLevel(_ level: SpeakLevel) {
        speakLevel = level
        if level == .off { speaker?.cut(); speaker = nil }
    }

    /// A voice phrase asked for `level`: apply it, tell the app, and say so (the way to hear it work).
    private func spokenFeedbackRequested(_ level: SpeakLevel) {
        setSpeakLevel(level)
        onSpeakLevelChange?(level)
        if level != .off { speak(level == .all ? "Spoken feedback all." : "Spoken feedback on.", kind: "confirmation") }
    }

    /// Says what `cue` is at the current level, if anything. `row` marks a task-slot finish line, said once per row.
    /// With `speakAnswers` on, every question and confirm is said whatever the level (plan P5).
    private func say(_ cue: FeedbackCue, kind: String, row: Int? = nil) {
        let questions = config.speakAnswers
        guard let line = SpokenFeedback.line(for: cue, level: speakLevel, questions: questions) else { return }
        if let row, !spokenRows.insert(row).inserted { return }
        if speak(line, kind: kind, always: questions && cue.asks), cue.asks { spokenQuestion = line }
    }

    /// The draft card put a message on screen: read aloud with `readDrafts` on (plan P5). The card's countdown holds
    /// until the reading ends; the user's speech cuts it, and an echo of it never sends or edits.
    private func readDraft(recipient: String?, text: String) {
        guard config.readDrafts, let line = QuestionSpeech.draft(recipient: recipient, text: text) else { return }
        speak(line, kind: "draft", always: true)
    }

    /// A question waits for the user's spoken answer.
    private var awaitingAnswer: Bool {
        writerAnswer.isWaiting || confirming || executor.draftCard.isOpen
            || runner.map { [.question, .confirm, .teach].contains($0.awaitedAnswer) } == true
    }

    /// Never in dictation (the words would be typed), sleep or while paused. Logged by kind and length; the words only
    /// with the private marker. `always`: spoken whatever `speakFeedback` says (an answer with `speakAnswers` on).
    @discardableResult
    func speak(_ line: String, kind: String, always: Bool = false) -> Bool {
        guard !stopped, modeMachine.mode == .command, speakLevel != .off || always else { return false }
        let voice = speaker ?? speakerFactory?() ?? FeedbackSpeaker(capture: { [weak self] in self?.mic })
        speaker = voice
        if var last = voice.current {
            if last.end == nil { last.end = .now }
            earlierLine = last
        }
        voice.speak(line)
        syncBusy()
        voiceGate?.warmOwnVoice(voice)   // NH-220: NoHands' own voice print, made once, ready before its echo
        PipelineLog.info("spoke \(kind), \(line.count) chars", detail: line)
        return true
    }

    /// What the user said while NoHands may be talking. A stop phrase is never an echo. Anything else that repeats the
    /// spoken line is NoHands' own voice heard back: dropped (true). `handle` cuts the speech for anything else, after
    /// the speaker check. A few words of a question that waits for its answer, heard over it, may be the answer or the
    /// question's own echo: never taken as the answer, NoHands says "Say that again." (plan P5).
    private func ownVoiceHeard(_ text: String, trace: LatencyTrace, busy: Bool) -> Bool {
        guard let speaker, !attention.isStop(text, busy: busy) else { return false }
        let verdict = SelfEcho.verdict(transcript: text, utteranceEnd: trace.utteranceEnd ?? .now,
                                       lines: [earlierLine, speaker.current].compactMap { $0 },
                                       question: awaitingAnswer ? spokenQuestion : nil)
        guard verdict != .user else { return false }
        let row = listeningID   // the merge window showed the words: that row must not stay "listening"
        listeningID = nil
        if verdict == .again {
            overlay.report(row ?? newPromptID(), text: text, status: .ignored(Self.heardOverQuestion))
            speak(QuestionSpeech.againLine, kind: "again", always: true)
            PipelineLog.utterance(trace: trace, transcript: text, outcome: "ignore(over the question)", detail: "ignore(over the question)")
            return true
        }
        if let row { overlay.report(row, text: text, status: .ignored("")) }
        PipelineLog.utterance(trace: trace, transcript: text, outcome: "ignore(own voice)", detail: "ignore(own voice)")
        return true
    }

    private func newPromptID() -> Int {
        nextPromptID += 1
        return nextPromptID
    }

    /// The merge window is holding `text` for more words, or a partial transcript shows what is being said: show it as
    /// a prompt that is still being spoken. Empty clears a row a partial opened for speech that came to nothing.
    private func listening(_ text: String) {
        guard !stopped else { return }
        guard !text.isEmpty else {
            if let id = listeningID { overlay.report(id, text: "", status: .ignored("")) }
            listeningID = nil
            stoppedFromPartial = nil   // the speech it came from ended without an utterance
            return
        }
        if fastStopActive { return }   // the row already says the task stopped
        let id = listeningID ?? newPromptID()
        listeningID = id
        overlay.report(id, text: text, status: .listening)
    }


    /// The last `runTask` ended because the user took over (their own key press, click or scroll).
    var tookOver = false

    // MARK: - Busy state and the stop lane (NH-214, NH-227)

    /// `isBusy` as the merge window's `emit` reads it, off the main actor; kept by `syncBusy`.
    private let busyFlag = OSAllocatedUnfairLock(initialState: false)
    /// The speech end of a stop the merge window released while busy that `stopReleased` acted on: that stop is absorbed
    /// when the consumer reaches it, and an utterance spoken before it is dropped.
    private var releasedStop: ContinuousClock.Instant?
    /// The speech end of the last stop `busy(_:)` handled, so the stop lane does not act on it again.
    private var handledStop: ContinuousClock.Instant?
    /// The watch of the spoken task that runs now (`watchingTask`), and whether a takeover ended it.
    var takeoverWatch: UserTakeoverWatch?
    var takeoverEnded = false
    /// The newest utterance that steered the running task: held after it if its words were never sent.
    private var steeredJob: Job?
    /// Re-reads `isBusy` once NoHands' speech has ended, so the flag does not stay set until the next utterance.
    private var busyRecheck: Task<Void, Never>?

    /// A task runs, the draft card is up, or NoHands' speech plays (or ended under a second ago): a near miss of a stop
    /// phrase stops then.
    var isBusy: Bool {
        activeTask != nil || executor.draftCard.isOpen || speaker.map { SpeakerRule.isSpeaking(at: .now, spoken: $0.current) } == true
    }

    /// Hands `isBusy` to the merge buffer and to `emit`.
    private func syncBusy() {
        let busy = isBusy
        busyFlag.withLock { $0 = busy }
        if let merge { Task { await merge.set(busy: busy) } }
        busyRecheck?.cancel()
        busyRecheck = nil
        if busy, activeTask == nil {   // busy only because NoHands speaks: look again when that may have ended
            busyRecheck = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { self?.syncBusy() }
            }
        }
    }

    /// The merge window released a stop while busy (NH-227): acted on at once, outside the job queue, so it never waits
    /// behind an earlier utterance (its speaker check, NH-220). With a task running it stops it, as a stop partial
    /// does; the queued stop is then absorbed by `handle`, and an utterance spoken before it is dropped there. Internal
    /// so tests can drive it.
    func stopReleased(_ text: String, trace: LatencyTrace) {
        guard !stopped, !fastStopActive, let at = trace.speechEnd, handledStop != at else { return }
        speaker?.cut()   // a stop phrase is never NoHands' own line heard back
        guard activeTask != nil || executor.draftCard.isOpen else { return }
        let row = listeningID ?? newPromptID()
        listeningID = nil
        releasedStop = at
        stopTask(Job(id: row, transcript: text, trace: trace, shown: true))
    }

    /// The stop lane already acted on this utterance (true): the stop itself is absorbed, and one spoken before it is
    /// dropped as a held job is on a stop.
    private func handledByStopLane(_ text: String, trace: LatencyTrace, row: Int?) -> Bool {
        guard let barrier = releasedStop, let at = trace.speechEnd else { return false }
        guard at <= barrier else { releasedStop = nil; return false }
        // The released stop itself, or a stop said just before it (two stops while the task unwound): absorbed.
        if at == barrier || attention.isStop(text, busy: true) {
            if at == barrier { releasedStop = nil }
            executor.releaseHeldButton()
            if let row { overlay.report(row, text: text, status: .stopped(PipelineText.stopping)) }
            PipelineLog.utterance(trace: trace, transcript: text, outcome: "stop (already stopped)", detail: "stop (already stopped)")
            return true
        }
        overlay.report(row ?? newPromptID(), text: text, status: .stopped(PipelineText.dropped))
        PipelineLog.utterance(trace: trace, transcript: text, outcome: "dropped", detail: "dropped")
        return true
    }

    /// The consent to pass to `SkillRunner.run` for a skill the user asked for outside a task (plan C4): the draft card.
    /// Run the skill inside the task slot, as a rewrite is, so other speech waits behind it; the card hears speech and
    /// stops either way.
    public var skillConsent: DraftCardConsent { executor.draftCard }

    /// The outcome of the most recent task (for tests and diagnostics).
    private(set) var lastTaskOutcome: TaskOutcome?
    var isTaskActive: Bool { activeTask != nil }

    public var isRunning: Bool { mic != nil }
    public var mode: Mode { modeMachine.mode }

    /// `observer` defaults to one built on `ax`; the app passes one with a larger AX budget so web page content is
    /// reached. `taskRunner` lets tests inject a runner (e.g. with a no-op sleep); by default one is built from the
    /// resolver, executor, observer and overlay.
    public init(config: AppConfig, transcriber: any Transcribing, resolver: (any IntentResolving)?,
                executor: ActionExecutor, overlay: any OverlayPresenting, ax: any ElementProviding = AXQuery(),
                observer: ScreenObserver? = nil, taskRunner: TaskRunner? = nil, harness: (any DesktopHarness)? = nil,
                commandLog: CommandLogStore? = nil, routes: (any RouteStoring)? = nil,
                corrections: CorrectionLogStore? = nil, memory: MemoryStore? = nil) {
        self.config = config
        self.memory = memory
        self.corrections = corrections
        self.speakLevel = config.speakFeedback
        self.commandLog = commandLog
        self.routes = routes
        self.attention = config.attentionGate
        self.transcriber = transcriber
        let observer = observer ?? ScreenObserver(ax: ax, maxElements: config.observedElementCap, harness: harness,
                                                  snapshotTimeoutMs: config.agentDesktopSnapshotMs)
        self.runner = taskRunner ?? resolver.map {
            TaskRunner(config: config, resolver: $0, executor: executor, observer: observer, overlay: overlay, harness: harness,
                       screenshots: config.visionEnabled ? WindowScreenshotter(ax: ax) : nil, routes: routes)
        }
        self.executor = executor
        executor.useRewriter(config: config)
        self.overlay = overlay
        self.ax = ax
        self.harness = harness
        let grammar = CommandGrammar(config: config.grammarConfig)
        self.mergeGrammar = OSAllocatedUnfairLock(initialState: grammar)
        let known = KnownTargetSources(watcher: executor.watcher, hardware: executor.hardware, screens: ax.screenRectsCG())
        self.knownTargets = known
        executor.onKeptRead = { known.kept($0) }
        self.modeMachine = ModeMachine(grammar: grammar, attention: config.attentionGate, macros: config.macros)
        executor.onModeChange = { [weak self] mode in
            guard let self else { return }
            self.modeMachine.apply(mode: mode)
            self.sleptByRule = false
            if mode != .command { self.speaker?.cut() }
            self.publishStatus()
        }
        executor.onSpokenFeedbackChange = { [weak self] level in self?.spokenFeedbackRequested(level) }
        look = Look(config: config)
        executor.onLookChange = { [weak self] change in self?.lookRequested(change) }
        // "read that" (NH-399): the user asked to hear it, so it is said at any spoken feedback level.
        executor.onReadAloud = { [weak self] text in self?.speak(text, kind: "selection", always: true) ?? false }
        overlay.setLook(labelSize: config.labelSize, overlayOpacity: config.overlayOpacity)
        executor.answerPanel.onShown = { [weak self] answer in self?.answerShown(answer) }
        installPrivateCompose()
        // Plan P5: questions are spoken, a draft may be read, and no answer wait times out while NoHands speaks.
        let spokenLine: @MainActor () -> SpokenLine? = { [weak self] in self?.speaker?.current }
        executor.draftCard.onAsk = { [weak self] what in self?.say(.confirm(verb: what), kind: "confirm") }
        executor.draftCard.onShowDraft = { [weak self] recipient, text in self?.readDraft(recipient: recipient, text: text) }
        executor.draftCard.spokenLine = spokenLine
        writerAnswer.spokenLine = spokenLine
        runner?.spokenLine = spokenLine
        runner?.memory = memory
        if config.acousticScoring, !config.attentionGate.isOn {   // candidates carry no attention word
            let mergeGrammar = self.mergeGrammar
            acoustic = AcousticRescorer(
                margins: config.acousticMargins, grammar: { mergeGrammar.withLock { $0 } }, macros: config.macros,
                context: { [weak self] end in await self?.acousticContext(end: end) ?? AcousticContext(mode: .sleep) },
                notice: { [weak self] message in Task { @MainActor in self?.onNotice?(message) } })
        }
        if config.intentBackend != .off {
            // Names come from Contacts only when it is already granted, and from local memory (plan P2). Scoring uses
            // the acoustic model when `acousticScoring` loaded it; without it only the unsure word is told.
            let acoustic = self.acoustic
            let source = KnownNameSource(memory: { MemoryStore.readDefault() })
            nameRescorer = NameRescorer(scorer: { await acoustic?.loadedScorer() }, names: { await source.names() })
        }
    }

    /// What acoustic scoring chooses among now: the mode, the front app, the kept read's names while it may serve,
    /// app names, the user's vocabulary, whether a task runs, whether NoHands was speaking when the voice ended at `end`
    /// (the echo check's own rule), and whether a task or a confirm waits for an answer.
    private func acousticContext(end: ContinuousClock.Instant) -> AcousticContext {
        AcousticContext(mode: modeMachine.mode, frontmost: frontmostBundleID(), screenNames: executor.keptNames(),
                        appNames: knownTargets.appNames(), vocabulary: config.vocabulary.entries.map(\.say),
                        taskRunning: isTaskActive, speaking: SpeakerRule.isSpeaking(at: end, spoken: speaker?.current),
                        awaitingAnswer: runner?.isAwaitingAnswer == true || confirming)
    }

    /// Looks pack phrases up in `packs` from the next utterance on. An utterance already being routed finishes on the
    /// old set: routing runs on the main actor, as this does.
    public func setPacks(_ packs: PackSet) {
        let grammar = mergeGrammar.withLock { state -> CommandGrammar in
            state = state.with(packs: packs)
            return state
        }
        modeMachine.use(grammar: grammar)
        self.packs = packs
        runner?.packs = packs
        pendingRunner?.packs = packs
    }

    /// Keeps the known-target close's lists current: the screens now and when the displays change, the running apps now
    /// and at each launch or quit, and a scan of the installed apps in the background at each start.
    private func watchApps() {
        let known = knownTargets, ax = self.ax
        known.setScreens(ax.screenRectsCG())
        known.setRunning(KnownTargetSources.runningAppNames())
        Task.detached { known.setInstalled(KnownTargetSources.installedAppNames()) }
        // The tabs a browser has now are not new (NH-235): read them at start and each time an app comes to the front.
        if config.recentMemory { executor.watchTabs(after: .zero) }
        let front = NSWorkspace.shared.frontmostApplication
        frontAppChanged(bundleID: front?.bundleIdentifier, name: front?.localizedName)
        guard appWatchers.isEmpty else { return }
        if !config.sleepInApps.isEmpty {
            appWatchers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundleID = app?.bundleIdentifier, name = app?.localizedName
                MainActor.assumeIsolated { self?.frontAppChanged(bundleID: bundleID, name: name) }
            })
        }
        if config.recentMemory {
            appWatchers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.executor.watchTabs() }
            })
        }
        appWatchers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { known.setScreens(ax.screenRectsCG()) }
        })
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            appWatchers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated {
                    known.setRunning(KnownTargetSources.runningAppNames())
                    if name == NSWorkspace.didTerminateApplicationNotification, let pid { known.appQuit(pid: pid) }
                }
            })
        }
    }

    /// Sleeps while a `sleepInApps` app is in front and wakes after, as "go to sleep" and "wake up" would (NH-403).
    /// NoHands itself coming forward (the command bar) changes nothing.
    private func frontAppChanged(bundleID: String?, name: String?) {
        guard !config.sleepInApps.isEmpty, bundleID != Bundle.main.bundleIdentifier else { return }
        let change = AppSleepRule.change(front: bundleID, apps: config.sleepInApps, asleep: modeMachine.mode == .sleep,
                                         sleptByRule: sleptByRule)
        guard change != .none else { return }
        let app = PackSummary.printable(name ?? bundleID ?? "app")
        modeMachine.apply(mode: change == .sleep ? .sleep : .command)
        sleptByRule = change == .sleep
        lastTask = nil
        if change == .sleep { speaker?.cut() }
        publishStatus()
        overlay.showHUD(change == .sleep ? "Asleep while \(app) is in front · say wake up" : "Awake again",
                        duration: .seconds(3))
        PipelineLog.info("sleepInApps: \(change == .sleep ? "asleep" : "awake")")
    }

    /// Moves new tasks to another backend from the next command on, without stopping the microphone. Builds a runner
    /// like `init` does (screenshots follow `config.visionEnabled`); a task already running finishes on its own
    /// runner, and a command held behind it goes to the new one. Other settings in `config` are not re-read.
    public func switchBackend(config: AppConfig, resolver: any IntentResolving, observer: ScreenObserver) {
        executor.useRewriter(config: config)
        replaceRunner(TaskRunner(config: config, resolver: resolver, executor: executor, observer: observer,
                                 overlay: overlay, harness: harness,
                                 screenshots: config.visionEnabled ? WindowScreenshotter(ax: ax) : nil, routes: routes))
    }

    /// Takes `new` at once when no task is running; otherwise holds it (the newest wins) until the task loop is between runs.
    func replaceRunner(_ new: TaskRunner) {
        new.packs = packs
        new.memory = memory
        lastTask = nil
        recent.clear()
        runnerGeneration += 1
        if activeTask == nil { runner = new; pendingRunner = nil } else { pendingRunner = new }
    }

    /// Called only where no runner is running: between runs inside the task loop.
    private func applyPendingRunner() {
        if let pendingRunner { runner = pendingRunner }
        pendingRunner = nil
    }

    /// What the grammar makes of `phrase`. Whether a text field has focus matters only to the edits that name words in
    /// the field, so the front app is asked (`textFocused`, an Accessibility read) only when it changes the answer.
    nonisolated static func parsed(_ phrase: String, grammar: CommandGrammar, frontmost: String?,
                                   textFocused: @Sendable () -> Bool) -> [Action]? {
        let plain = grammar.parse(phrase, frontmost: frontmost)
        let ifFocused = grammar.parse(phrase, frontmost: frontmost, textFocused: true)
        return plain == ifFocused || !textFocused() ? plain : ifFocused
    }

    /// Skips the merge window: a complete grammar command in command mode, a stop phrase in any mode, and the
    /// dictation commands (escape phrases, "scratch that", "delete word", text edits) in dictation mode. Internal so tests build their MergeBuffer the same way.
    /// With the attention word on, a command mode grammar command counts only after the word ("computer, go back").
    nonisolated static func isComplete(_ transcript: String, mode: Mode, grammar: CommandGrammar, macros: Macros = Macros(),
                                       attention: AttentionGate = .off, frontmost: String? = nil,
                                       textFocused: @Sendable () -> Bool = { false }) -> Bool {
        if attention.isStop(transcript) { return true }
        switch mode {
        case .command:
            // "spell" always waits the merge window: a pause mid-spelling must not type half and send the rest to the model.
            func complete(_ phrase: String) -> Bool {
                CommandGrammar.normalize(phrase).first != "spell"
                    && (parsed(phrase, grammar: grammar, frontmost: frontmost, textFocused: textFocused) != nil
                        || macros.match(phrase) != nil)   // a macro name is whole, like a grammar command
            }
            switch attention.check(transcript) {
            case .off: return complete(transcript)
            case .addressed(let rest): return complete(rest)
            case .wordOnly, .notAddressed: return false
            }
        case .dictation: return ModeMachine.isDictationCommand(transcript, attention: attention)
        case .sleep: return false
        }
    }

    /// One unit of work for the serial ASR loop. `partial` decodes the audio so far while the user speaks; `pause` does
    /// the same at the short pause, `early` at the VAD's early silence, both while the utterance is still open; `full`
    /// is the closed utterance; `abandoned` says the VAD ended speech too short to transcribe (no decode), queued after
    /// that speech's passes so none of them runs after the merge buffer hears it.
    struct ASRJob: Sendable {
        enum Kind: Sendable { case partial, pause, early, full, abandoned }
        var kind: Kind
        var segment: UtteranceSegment
        /// When the job was created: the full job's utterance end, or the moment of the short silence.
        var at: ContinuousClock.Instant
        /// When the last voiced chunk arrived.
        var voiceEnd: ContinuousClock.Instant?
        /// A `pause` or `early` pass: the end-of-utterance model heard the speaker finish by this point (NH-228).
        var endOfTurn = false
    }

    /// Acoustic scoring of a closed utterance (NH-219): the words, the audio, and when the voice ended.
    public typealias Rescore = @Sendable (String, [Float], ContinuousClock.Instant) async -> String
    /// Fixes a misheard recipient name by sound and keeps what the recognizer was unsure of (plan P2).
    public typealias NameFix = @Sendable (String, Heard, [Float]) async -> String

    /// The ASR loop: transcribes jobs one at a time, so an early pass always finishes before the full pass of its
    /// segment. Internal so tests can drive it with a fake transcriber. Every transcript goes through `vocabulary`
    /// before anything else sees it, except a stop or a mode phrase, which is passed on as heard (`Vocabulary.rewrite`).
    /// With `partials` on, partial, pause and early passes go to `onPartial` (the stop fast path) and the merge buffer's
    /// listening row; partial decode times set `cadence`. `rescore` (acoustic scoring) may replace a closed utterance's
    /// transcript with a candidate phrase the audio supports. Passes run only within the ledger's early limit (4 s of an
    /// open utterance): longer speech shows its words when it ends, and a stop in it takes the normal path.
    nonisolated static func runASR(_ jobs: PipelineQueue<ASRJob>, transcriber: any Transcribing, merge: MergeBuffer,
                                   vocabulary: Vocabulary = Vocabulary(), attention: AttentionGate = .off,
                                   cadence: OSAllocatedUnfairLock<PartialCadence>? = nil, partials: Bool = true,
                                   rescore: Rescore? = nil, names: NameFix? = nil,
                                   onPartial: @escaping @Sendable (PartialTranscript, LatencyTrace) -> Void = { _, _ in }) async {
        func corrected(_ heard: String) -> String { vocabulary.rewrite(heard, attention: attention) }
        var ledger = EarlyCloseLedger()
        var stabilizer = PartialStabilizer()
        var segmentID: Int?
        // The words of an early pass held only for safety (destructive or asks first), and how much audio it heard.
        var held: (segment: Int, samples: Int, text: String)?
        for await job in jobs {
            var trace = LatencyTrace()
            trace.speechEnd = job.at
            trace.voiceEnd = job.voiceEnd
            if job.segment.id != segmentID { stabilizer.reset(); segmentID = job.segment.id }
            switch job.kind {
            case .abandoned:
                stabilizer.reset()
                await merge.speechAbandoned()
            case .partial, .pause, .early:
                // The utterance is still open: a pass that is skipped, fails or hears nothing changes nothing.
                guard let audio = ledger.audio(forEarly: job.segment) else { continue }
                let text: String
                do {
                    let t0 = ContinuousClock.now
                    text = corrected(try await transcriber.transcribe(audio))
                    if job.kind == .partial { cadence?.withLock { $0.record(decodeMs: Int(t0.duration(to: .now) / .milliseconds(1))) } }
                } catch {
                    PipelineLog.error("asr error (\(job.kind) pass skipped)", detail: "\(error)")
                    continue
                }
                trace.asrDone = .now
                guard !text.isEmpty else { continue }
                if partials { onPartial(job.kind == .partial ? stabilizer.update(text) : stabilizer.atPause(text), trace) }
                // Record only an accepted close; a rejected one leaves the whole segment to the later passes.
                let accepted: Bool
                switch job.kind {
                case .pause: accepted = await merge.pauseTranscript(text, trace: trace, endOfTurn: job.endOfTurn)
                case .early: accepted = await merge.earlyTranscript(text, trace: trace, endOfTurn: job.endOfTurn)
                default: accepted = false
                }
                if accepted { ledger.recordEarlyClose(job.segment) } else if partials { await merge.partial(text) }
                if !accepted, job.kind == .early, await merge.isHeldForSafety(text) {
                    held = (job.segment.id, job.segment.samples.count, text)
                }
            case .full:
                stabilizer.reset()
                defer { held = nil }
                // Nothing was said after the early pass that heard a held command: act on those words, as the early
                // close did before the command was made to wait, rather than on a new decode of the same speech.
                if let h = held, h.segment == job.segment.id, ledger.silentAfter(h.samples, in: job.segment) {
                    _ = ledger.audio(forFull: job.segment)   // closes the segment in the ledger
                    trace.asrDone = .now
                    await merge.transcript(h.text, trace: trace)
                    continue
                }
                guard let audio = ledger.audio(forFull: job.segment) else {
                    await merge.speechAbandoned()   // an early close already used all the voiced audio
                    continue
                }
                do {
                    let heard = try await transcriber.heard(audio)
                    var text = corrected(heard.text)
                    // Acoustic scoring (NH-219) judges one utterance alone: not words that join held ones (the merged
                    // command may need the exact words), and not with an attention word (no candidate carries it).
                    if let rescore, !text.isEmpty, !attention.isOn, !(await merge.isHolding) {
                        text = await rescore(text, audio, trace.utteranceEnd ?? .now)
                    }
                    // A request that names a person, in command mode (plan P2): the name may be fixed by sound.
                    if let names, !text.isEmpty, await merge.inCommandMode { text = await names(text, heard, audio) }
                    trace.asrDone = .now
                    if text.isEmpty {
                        await merge.speechAbandoned()
                    } else {
                        await merge.transcript(text, trace: trace)
                    }
                } catch {
                    PipelineLog.error("asr error (utterance skipped)", detail: "\(error)")
                    await merge.speechAbandoned()
                }
            }
        }
    }

    /// How the recognizer queue treats a job: a closed utterance (it may be a stop) is kept; speech too short to
    /// transcribe goes before it when the queue is full, so noise never pushes a stop out (a dropped one is still told
    /// to the merge buffer); a partial replaces the one queued, in real time.
    nonisolated static func queuePriority(_ kind: ASRJob.Kind, realTime: Bool = true) -> BoundedQueue<ASRJob>.Priority {
        switch kind {
        case .full: .keep
        case .early, .pause, .abandoned: .normal
        case .partial: realTime ? .latest : .normal
        }
    }

    /// The recognizer queue dropped `dropped`: each closed utterance among them is told to the merge buffer as abandoned
    /// speech, so a merge waiting for its words resumes its window and a `listening…` row its partial opened is cleared.
    nonisolated static func recognizerDropped(_ dropped: [ASRJob], merge: MergeBuffer) async {
        for job in dropped where job.kind == .full || job.kind == .abandoned { await merge.speechAbandoned() }
    }

    /// Loads VAD, warms up ASR (first call only) and starts the microphone.
    public func start() async throws {
        guard mic == nil, !starting else { return }
        starting = true
        defer { starting = false }
        let requested = stopGeneration
        stopped = false

        // A consumer from a previous session may still be executing an utterance; let it finish first so
        // execution stays strictly serialized across pause/resume.
        await consumer?.value
        consumer = nil
        // stop() always cancels activeTask, so the old task's held-job loop sees Task.isCancelled and ends promptly.
        await activeTask?.value

        if vad == nil { vad = try await VoiceActivity(silenceMs: config.silenceMs, earlySilenceMs: config.earlySilenceMs) }
        let vad = self.vad!
        await vad.reset()
        if !warmedUp { warmedUp = await warmUp() }

        guard requested == stopGeneration else { return }   // stop()/pause() arrived while we were loading

        let (chunks, chunkCont) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .unbounded)
        // Recognizer passes: early and pause passes may be dropped, oldest first (the full pass still runs); a partial
        // replaces the one waiting; a closed utterance is dropped only when 8 are waiting (the recognizer is stuck).
        let utterances = PipelineQueue<ASRJob>(capacity: 4, hardLimit: 8)
        // Transcripts waiting for the consumer: a stop is never dropped; anything else is, oldest first, and reported.
        let jobs = PipelineQueue<Job>(capacity: 2)

        let mergeGrammar = self.mergeGrammar
        let attention = self.attention
        let vocabulary = config.vocabulary
        let macros = config.macros
        // A command an optional argument could follow is held for it only while something hears speech resume (NH-228).
        let resumes = config.partialTranscripts
        let policy: @Sendable () -> EndpointPolicy = {
            var policy = EndpointPolicy(grammar: mergeGrammar.withLock { $0 }, attention: attention, macros: macros)
            policy.optionalContinuations = resumes
            return policy
        }
        let front = FrontmostApp.shared   // a pack phrase closes the merge window early, like a global one
        let ax = self.ax   // asked only for a text edit that names words in the field
        let known = knownTargets
        let busyFlag = self.busyFlag
        watchApps()
        let merge = MergeBuffer(
            merger: UtteranceMerger(windowMs: config.mergeWindowMs, unfinishedWindowMs: config.mergeWindowUnfinishedMs,
                                    completeWindowMs: config.mergeWindowCompleteMs),
            gate: attention,
            isComplete: { Self.isComplete($0, mode: $1, grammar: mergeGrammar.withLock { $0 }, macros: macros, attention: attention, frontmost: front.bundleID,
                                          textFocused: { ax.isTextFocused() }) },
            wait: { policy()
                        .wait(for: $0, mode: $1, frontmost: front.bundleID, textFocused: { ax.isTextFocused() },
                              known: known.current()) },
            heldForSafety: { policy()
                                 .isHeldForSafety($0, mode: $1, frontmost: front.bundleID, textFocused: { ax.isTextFocused() }) },
            optional: { policy()
                            .takesOptionalContinuation($0, mode: $1, frontmost: front.bundleID, textFocused: { ax.isTextFocused() }) },
            endOfTurn: { policy()
                             .closesOnEndOfTurn($0, mode: $1, frontmost: front.bundleID, textFocused: { ax.isTextFocused() }) },
            onHold: { [weak self] text in
                Task { @MainActor in self?.listening(text) }
            },
            emit: { text, trace in
                // The row id is given on the main actor when the job is handled (see `handle`).
                let busy = busyFlag.withLock { $0 }
                let stop = attention.isStop(text, busy: busy)
                let dropped = jobs.push(Job(id: 0, transcript: text, trace: trace, busy: busy), stop ? .keep : .normal)
                // A stop is also acted on now, so it never waits behind the utterance the consumer is on (NH-227).
                if stop { Task { @MainActor [weak self] in self?.stopReleased(text, trace: trace) } }
                if !dropped.isEmpty { Task { @MainActor [weak self] in self?.reportBusyDrops(dropped) } }
            })
        self.merge = merge
        await merge.set(mode: modeMachine.mode)
        syncBusy()

        let echoWanted = config.echoCancellation
        let partials = config.partialTranscripts
        // Partial transcripts and the short pause need the audio in finer steps than the VAD's 256 ms chunks.
        let capture = try MicrophoneCapture(echoCancellation: echoWanted, chunkSize: partials ? 1024 : SpeechFrontEnd.vadChunk)
        capture.onEvent = { [weak self] event in
            if case .failed(let message) = event {
                PipelineLog.error("[mic] failure", detail: message)
                Task { @MainActor in
                    guard let self else { return }
                    self.overlay.showHUD("microphone error")
                    self.stop()
                    self.onError?("microphone failed")
                }
            } else if case .echoCancellation(false) = event, echoWanted {
                PipelineLog.warning("[mic] echo cancellation unavailable; listening without it")
            } else {
                PipelineLog.info("[mic] \(event)")
            }
        }

        let transcriber = self.transcriber
        let rescore: Rescore?
        if let acoustic {
            Task.detached { await acoustic.load() }
            rescore = { @Sendable text, audio, end in await acoustic.rescore(text, audio: audio, end: end).text }
        } else {
            rescore = nil
        }

        let nameFix: NameFix?
        if let nameRescorer {
            let unsure = self.unsureWords
            nameFix = { @Sendable text, heard, audio in
                let out = await nameRescorer.fix(text, heard: heard, audio: audio)
                unsure.withLock { $0 = out.unsure.map { [$0] } ?? [] }
                return out.text
            }
        } else {
            nameFix = nil
        }
        let shortPauseMs = config.shortPauseMs
        let speakerTap = self.speakerTap
        let cadence = OSAllocatedUnfairLock(initialState: PartialCadence())
        let endOfTurn = partials && config.endOfTurnModel ? endOfTurnModel() : nil
        let silenceMs = config.silenceMs
        let vadTask = Task.detached {
            var front = SpeechFrontEnd(vad: vad, merge: merge, partials: partials, shortPauseMs: shortPauseMs, cadence: cadence)
            var turns = EndOfTurnFeed(detector: nil)
            func send(_ job: ASRJob) async {
                if job.kind != .abandoned { speakerTap.record(job) }   // no audio, no transcript
                let dropped = utterances.push(job, Self.queuePriority(job.kind))
                guard !dropped.isEmpty else { return }
                // As if the speech came to nothing: a pending merge resumes its window, a partial's row clears.
                await Self.recognizerDropped(dropped, merge: merge)
                if dropped.contains(where: { $0.kind == .full }) {
                    PipelineLog.warning("asr backlog: dropped a closed utterance (the recognizer is too far behind)")
                    Task { @MainActor [weak self] in self?.overlay.showHUD(PipelineText.skippedBusy) }
                } else if dropped.contains(where: { $0.kind == .early || $0.kind == .pause }) {
                    PipelineLog.warning("asr backlog: skipped an early pass (the full pass still runs)")
                }
            }
            for await piece in chunks {
                // The end-of-utterance model is used once it has loaded (NH-228); until then, or if it can't load, the
                // waits are by silence only.
                if turns.detector == nil, let model = endOfTurn?.withLock({ $0 }) {
                    turns = EndOfTurnFeed(detector: model, silenceMs: silenceMs, wantsPass: { await merge.wantsPausePass })
                }
                let jobs = await front.feed(piece).jobs
                // A piece that only asks for a partial needs no tag: queued before the model hears the piece, so its
                // time never delays the partial (the stop fast path).
                let sent = jobs.allSatisfy { $0.kind == .partial } ? jobs : []
                for job in sent { await send(job) }
                for job in await turns.step(jobs, piece: piece) where sent.isEmpty || job.kind != .partial { await send(job) }
            }
            utterances.finish()
        }
        let asrTask = Task.detached {
            await Self.runASR(utterances, transcriber: transcriber, merge: merge, vocabulary: vocabulary, attention: attention,
                              cadence: cadence, partials: partials, rescore: rescore, names: nameFix, onPartial: { [weak self] partial, trace in
                                  Task { @MainActor in self?.partialHeard(partial, trace: trace) }
                              })
            jobs.finish()
        }
        // The single serial consumer: each job is fully handled (including awaiting the executor) before the next.
        let execTask = Task { @MainActor [weak self] in
            for await job in jobs {
                guard !Task.isCancelled, let self else { break }
                await self.handle(transcript: job.transcript, trace: job.trace, busy: job.busy)
            }
        }
        consumer = execTask
        tasks = [vadTask, asrTask]

        do {
            try capture.start { chunkCont.yield($0) }
        } catch {
            chunkCont.finish()
            tasks.forEach { $0.cancel() }
            tasks = []
            consumer?.cancel()
            throw error
        }
        mic = capture
        publishStatus()
    }

    /// Stops the microphone and drops any queued audio. Safe to call repeatedly.
    public func stop() {
        stopGeneration += 1
        lastTask = nil
        recent.clear()
        stopped = true
        dropSpeculation()
        closePick(.stopped(PipelineText.cancelled))
        executor.draftCard.stop()
        executor.answerPanel.close()
        speaker?.cut()
        mic?.stop()
        mic = nil
        for t in tasks { t.cancel() }
        tasks = []
        executor.releaseAll()   // release a held mouse button and drop any grid/labels overlay
        if let heldJob { reportDropped(heldJob, log: false) }
        heldJob = nil
        stoppedFromPartial = nil
        modeMachine.forgetDictationRecord()   // "scratch that" after a pause must not delete text it never typed
        runner?.cancel()
        runner?.dropPrepared()
        releasedStop = nil
        activeTask?.cancel()    // also covers a cancel() that lands before run() starts (run() clears its flag)
        if let merge { Task { await merge.reset() } }
        merge = nil
        consumer?.cancel()   // kept (not nil-ed) so start() can await an in-flight utterance
    }

    public func pause() { stop() }
    public func resume() async throws { try await start() }

    // MARK: - private

    /// The slot the end-of-utterance model is loaded into, behind its one `BoundedDetector` (every session's calls go
    /// through it, so a late call from a stopped session never interleaves with the next); starts the load (first use
    /// downloads the model) once.
    private func endOfTurnModel() -> OSAllocatedUnfairLock<BoundedDetector?> {
        if let slot = endOfTurnSlot { return slot }
        let slot = OSAllocatedUnfairLock<BoundedDetector?>(initialState: nil)
        endOfTurnSlot = slot
        Task.detached {
            let t0 = ContinuousClock.now
            do {
                let model = try await EndOfTurnModel.load()
                let bounded = BoundedDetector(model)
                slot.withLock { $0 = bounded }
                PipelineLog.info("[eou] end-of-utterance model loaded in \(Int(t0.duration(to: .now) / .milliseconds(1))) ms")
            } catch {
                PipelineLog.error("[eou] can't load the end-of-utterance model; waits by silence only", detail: "\(error)")
            }
        }
        return slot
    }

    /// Returns true when the warm-up transcription succeeded.
    private func warmUp() async -> Bool {
        let samples = (0..<16_000).map { _ in Float.random(in: -0.002...0.002) }
        let t0 = ContinuousClock.now
        do {
            _ = try await transcriber.transcribe(samples)
        } catch {
            PipelineLog.error("[asr] warm-up failed", detail: "\(error)")
            onError?("warm-up failed")
            return false
        }
        let ms = Int(t0.duration(to: .now) / .milliseconds(1))
        PipelineLog.info("[asr] warm-up transcription took \(ms) ms")
        if ms > 300 {
            PipelineLog.warning("[asr] warm-up took \(ms) ms (> 300 ms); recognition may be slow")
            onNotice?("ASR warm-up slow (\(ms) ms)")
        }
        return true
    }

    /// Checked immediately before every executor call: a job in flight at Pause must never execute afterwards.
    var canExecute: Bool { !Task.isCancelled && !stopped }

    private func publishStatus() {
        onStatus?(modeMachine.mode, lastTranscript)
        if let merge { let m = modeMachine.mode; Task { await merge.set(mode: m) } }
    }

    /// A partial transcript arrived (main actor, outside the utterance and job queues). A stop phrase while a task runs
    /// or NoHands speaks stops it now (`StopFastPath`); the stop utterance it is part of is absorbed later. Internal
    /// so tests can drive it.
    func partialHeard(_ partial: PartialTranscript, trace: LatencyTrace) {
        guard !stopped, !fastStopActive else { return }
        syncBusy()
        let speaking = speaker?.current.map { $0.end == nil } ?? false
        let state = StopFastPath.State(mode: modeMachine.mode, taskRunning: activeTask != nil || executor.draftCard.isOpen,
                                       speaking: speaking)
        guard StopFastPath.shouldStop(partial, state: state, attention: attention) else {
            if !tryItOnly { prepareEarly(partial); speculate(partial) }
            return
        }
        dropSpeculation()
        // NoHands' own line heard back ("Stopped the video.") is not the user: the full utterance decides, and a real stop
        // still stops there.
        if SelfEcho.isEcho(transcript: partial.text, utteranceEnd: trace.speechEnd ?? .now, spoken: speaker?.current) { return }
        speaker?.cut()
        // With no task, cutting the speech is all: the stop utterance still runs as usual when it ends ("cancel" hides
        // the numbers and closes a file list).
        guard activeTask != nil || executor.draftCard.isOpen else { return }
        let row = listeningID ?? newPromptID()
        listeningID = nil
        stoppedFromPartial = .now
        stopTask(Job(id: row, transcript: partial.text, trace: trace, shown: true))
    }

    /// The speculative router call in the air (plan P1) and the rule that decides start, keep, cancel and reuse.
    private var flight: SpeculativeFlight?
    private var speculation = SpeculationTracker()

    /// Early start (NH-227): words still being spoken that are clearly a task request start its harmless part.
    private func prepareEarly(_ partial: PartialTranscript) {
        guard config.earlyStart, activeTask == nil, let runner, !runner.hasPreparedStart,
              EarlyStart.shouldPrepare(partial, mode: modeMachine.mode, grammar: mergeGrammar.withLock { $0 },
                                       attention: attention, macros: config.macros, frontmost: frontmostBundleID())
        else { return }
        PipelineLog.info("early start: preparing a task")
        runner.prepare(mode: modeMachine.mode)
    }

    // MARK: - Speculative start (plan P1)

    /// A partial of the open utterance (not a stop): starts, keeps or cancels the speculative router call. Only on the
    /// local router path with `speculativeStart` on, and only while nothing runs and NoHands is not busy: words heard
    /// while busy may be an answer, a yes or steering.
    private func speculate(_ partial: PartialTranscript) {
        guard config.speculativeStart, !stopped, activeTask == nil, !isBusy, let runner,
              LoopChooser.useRouter(runner.config.localTasks, backend: runner.config.effectiveBackend) else {
            dropSpeculation()
            return
        }
        let grammar = mergeGrammar.withLock { $0 }, front = frontmostBundleID()
        let eligible = SpeculativeStart.words(partial, mode: modeMachine.mode, grammar: grammar, attention: attention,
                                              macros: config.macros, frontmost: front)
        switch speculation.heard(partial, said: Steering.words(partial.text, attention: attention), eligible: eligible) {
        case .keep: break
        case .cancel:
            flight?.cancel()
            flight = nil
        case .start(let words):
            flight?.cancel()
            let request = RouterRequest(say: words, app: ax.frontmostAppName() ?? "Finder", grammar: grammar, frontmost: front)
            flight = SpeculativeFlight(request: request, model: routerModel(runner.config))
        }
    }

    /// The utterance closed with `text`: the call in the air when it asked these same words, else nil (and it is
    /// cancelled). The tracker is clear either way.
    private func takeSpeculation(for text: String) -> SpeculativeFlight? {
        let same = speculation.confirm(Steering.words(text, attention: attention))
        let taken = flight
        flight = nil
        if !same { taken?.cancel(); return nil }
        return taken
    }

    /// Cancels the call in the air, if any (a stop, a pause, busy).
    private func dropSpeculation() {
        flight?.cancel()
        flight = nil
        speculation.reset()
    }

    /// The job queue was full and pushed out `dropped` (never a stop): each gets its own row as dropped, a log line and
    /// a command log entry.
    private func reportBusyDrops(_ dropped: [Job]) {
        for job in dropped {
            let row = newPromptID()
            overlay.report(row, text: job.transcript, status: .dropped(PipelineText.skippedBusy))
            PipelineLog.utterance(trace: job.trace, transcript: job.transcript, outcome: "dropped (busy)", detail: "dropped (busy)")
            recordCommand(CommandLogEntry(date: Date(), phrase: job.transcript, resolver: .none, steps: [],
                                          outcome: .ignored(PipelineText.skippedBusy), durationMs: 0))
        }
        overlay.showHUD(PipelineText.skippedBusy)
    }

    /// Routes one transcript and executes it. Internal so tests can drive the pipeline without audio.
    /// Returns once the utterance is handled; an LLM utterance only starts a task (see `waitForTask()`).
    /// `busy`: NoHands was busy when the words closed (the merge window's reading); busy now counts too.
    func handle(transcript text: String, trace: LatencyTrace, busy wasBusy: Bool = false) async {
        syncBusy()
        let busy = wasBusy || isBusy   // read once: a task that ends while this waits does not change the answer
        // The speculative call on these words, if any (plan P1): handed to `process`, cancelled on every other path.
        var flight = takeSpeculation(for: text)
        defer { flight?.cancel() }
        if let at = stoppedFromPartial {
            stoppedFromPartial = nil   // the first utterance after an instant stop ends its window, whatever it is
            // A task was running when the partial stopped it, so a near miss ("Aboard." for the partial's "abort")
            // is that same stop too: never a second `stopping` row, or a request once the task has ended (NH-231).
            if at.duration(to: .now) < Self.fastStopWindow, attention.isStop(text, busy: true) {
                // The stop a partial already acted on (task cancelled, held job dropped, row shown): it only lets go
                // of a held mouse button. The stop lane, if the merge window also handed it these words, does nothing.
                handledStop = trace.speechEnd
                executor.releaseHeldButton()
                PipelineLog.utterance(trace: trace, transcript: text, outcome: "stop (already stopped)", detail: "stop (already stopped)")
                return
            }
        }
        if handledByStopLane(text, trace: trace, row: nil) { return }
        if ownVoiceHeard(text, trace: trace, busy: busy) { return }
        // The words the merge window was showing become this prompt's row; otherwise it gets a new one.
        let row = listeningID
        listeningID = nil
        if await voiceGateDrops(text, trace: trace, row: row, busy: busy) { return }
        // A stop released while this utterance waited on its speaker check (NH-227).
        if handledByStopLane(text, trace: trace, row: row) { return }
        speaker?.cut()   // anything else, a stop included, is the user: NoHands stops talking
        let job = Job(id: row ?? newPromptID(), transcript: text, trace: trace, shown: row != nil, busy: busy)
        if Steering.classify(text, state: .init(mode: modeMachine.mode, conversation: runner?.acceptsSteering == true),
                             attention: attention) == .presence {
            // "can you hear me" (NH-395): answered before the task, the draft card or a waiting question hears it, and
            // none of them sees it. Spoken as an answer is: with `speakAnswers` on, or at any spoken feedback level.
            overlay.report(job.id, text: text, status: .done(Steering.presenceReply))
            speak(Steering.presenceReply, kind: "answer", always: config.speakAnswers)
            PipelineLog.utterance(trace: trace, transcript: text, outcome: "presence", detail: "presence")
            return
        }
        if activeTask == nil, !executor.draftCard.isOpen, answerPanelHeard(text, trace: trace, row: job.id) { return }
        // The draft card hears speech first, even when no task slot holds it (L2 may run a skill outside one).
        if activeTask != nil || executor.draftCard.isOpen { self.busy(job); return }
        let handed = flight
        flight = nil
        if let pending = await process(job, flight: handed) { startTask(pending) }
    }

    /// A request typed in the command bar (plan U1). It joins here what `handle(transcript:)` does once the words are
    /// the user's: the answer panel, the draft card and any waiting question hear it first, a running task holds it
    /// (a typed "stop" stops it), and otherwise `process` routes it as speech is routed. What is left out is on
    /// purpose (`EntrySource`): no echo, speaker or stop-lane check (it is not sound), no attention word needed
    /// (`TypedEntry.asHeard`), dictation and sleep do not swallow it (`ModeMachine.routeTyped`), a stop is exact, and
    /// the corrections log does not count it. False when nothing ran: an empty line, or the pipeline is paused.
    @discardableResult
    public func handleTyped(_ typed: String) async -> Bool {
        guard !stopped, let text = TypedEntry.asHeard(typed, attention: attention) else { return false }
        syncBusy()
        speaker?.cut()   // the user acted: NoHands stops talking, as for any utterance
        var trace = LatencyTrace()
        trace.speechEnd = .now   // Return is the end of the request: the held-job age limit counts from it
        trace.asrDone = .now
        let job = Job(id: newPromptID(), transcript: text, trace: trace, source: .typed)
        if activeTask == nil, !executor.draftCard.isOpen, answerPanelHeard(text, trace: trace, row: job.id) { return true }
        if activeTask != nil || executor.draftCard.isOpen { busy(job); return true }
        if let pending = await process(job) { startTask(pending) }
        return true
    }

    /// A task runs or the draft card is up: what Escape in the command bar stops.
    public var hasRunningRequest: Bool { activeTask != nil || executor.draftCard.isOpen }

    /// Waits until no task is running (including held jobs handled after it). For tests.
    func waitForTask() async {
        while let task = activeTask { await task.value }
    }

    /// Waits until the open file list's timer has run out (it closes a list nobody answered). For tests.
    func waitForPickTimer() async { await openPick?.timer.value }

    /// An utterance arrived while a task runs: a stop phrase cancels the task (and drops the held job); while the
    /// task waits for a spoken yes, the words are its answer (a yes needs the attention word when one is set; any
    /// other reply only stops the task); while it waits for the answer to a question, the next addressed words are
    /// the answer; anything else replaces the held job.
    private func busy(_ job: Job) {
        guard !stopped else { return }
        if job.source.isStop(job.transcript, attention: attention, busy: true) {
            handledStop = job.trace.speechEnd
            stopTask(job)
        } else if let line = executor.draftCard.hear(job.transcript) {
            // The draft card is up (plan C4): its edits, "send it", or a yes to its question. Never routed as a command.
            if line.isEmpty {
                if job.shown { overlay.report(job.id, text: job.transcript, status: .ignored("")) }
            } else {
                overlay.report(job.id, text: job.transcript, status: .done(line))
            }
            PipelineLog.utterance(trace: job.trace, transcript: job.transcript, outcome: "draft card", detail: "draft card: \(line)")
        } else if writerAnswer.isWaiting {
            // The writer asked which person (L3): these words answer it and are never routed as a command.
            var reply = job.transcript
            if case .addressed(let rest) = attention.check(reply) { reply = rest }
            writerAnswer.give(reply)
            overlay.report(job.id, text: job.transcript, status: .done(reply))
            PipelineLog.utterance(trace: job.trace, transcript: job.transcript, outcome: "answer", detail: "answer")
        } else if confirming {
            // A held fixed phrase: these words are its answer and are never routed as a command. Anything but a yes
            // (an unaddressed reply with the attention word on included) drops the phrase.
            let yes = ConfirmAnswer.isYes(job.transcript, attention: config.attentionGate)
            overlay.report(job.id, text: job.transcript, status: .done(job.transcript))
            PipelineLog.utterance(trace: job.trace, transcript: job.transcript, outcome: "answer", detail: "answer")
            endConfirmWait(yes ? .yes : .no)
        } else if let runner, runner.awaitedAnswer == .question || runner.awaitedAnswer == .teach {
            // A question the model asked, or a teach step waiting (next, skip, do it for me): stray speech is dropped
            // and the wait goes on; an addressed utterance is the answer, without the attention word.
            if isUnaddressed(job.transcript) {
                if job.shown { overlay.report(job.id, text: job.transcript, status: .ignored("")) }
                PipelineLog.utterance(trace: job.trace, transcript: job.transcript, outcome: "ignore(not addressed)", detail: "ignore(not addressed)")
            } else {
                var reply = job.transcript
                if case .addressed(let rest) = attention.check(reply) { reply = rest }
                runner.answer(reply)
                overlay.report(job.id, text: job.transcript, status: .done(reply))
                PipelineLog.utterance(trace: job.trace, transcript: job.transcript, outcome: "answer", detail: "answer")
            }
        } else if let runner, runner.awaitedAnswer == .confirm {
            runner.answer(job.transcript)
            overlay.report(job.id, text: job.transcript, status: .done(job.transcript))
            PipelineLog.utterance(trace: job.trace, transcript: job.transcript, outcome: "answer", detail: "answer")
        } else if isUnaddressed(job.transcript) {
            // Stray speech must not replace a real held command: drop it, silently.
            if job.shown { overlay.report(job.id, text: job.transcript, status: .ignored("")) }
            PipelineLog.utterance(trace: job.trace, transcript: job.transcript, outcome: "ignore(not addressed)", detail: "ignore(not addressed)")
        } else if let runner, runner.awaitedAnswer == .resume {
            // A task paused because the user took over (NH-227): "continue" resumes it; anything else ends it and then
            // runs as a new request.
            runner.answer(job.transcript)
            if TaskPause.isResume(job.transcript, attention: attention) {
                overlay.report(job.id, text: job.transcript, status: .done(""))
                PipelineLog.utterance(trace: job.trace, transcript: job.transcript, outcome: "resume", detail: "resume")
            } else {
                hold(job)
            }
        } else if let runner, runner.acceptsSteering, DryRun.strip(job.transcript, attention: attention) == nil,
                  case let verdict = Steering.classify(job.transcript, state: .init(mode: modeMachine.mode, conversation: true),
                                                       attention: attention),
                  verdict == .append || verdict == .cancelAndAppend {
            // Words for the running task (NH-227): sent with its next turn; a negation cuts off the step in flight.
            runner.steer(Steering.words(job.transcript, attention: attention), cancelStep: verdict == .cancelAndAppend)
            steeredJob = job
            overlay.report(job.id, text: job.transcript, status: .done(TaskRunner.addedToTask))
            let kind = verdict == .append ? "steer" : "steer(cancel)"
            PipelineLog.utterance(trace: job.trace, transcript: job.transcript, outcome: kind, detail: kind)
        } else {
            hold(job)
        }
    }

    /// Holds `job` until the task ends; newest wins.
    private func hold(_ job: Job) {
        if let replaced = heldJob { reportDropped(replaced) }   // newest wins; the old row must not stay "held"
        heldJob = job
        overlay.report(job.id, text: job.transcript, status: .held)
        PipelineLog.utterance(trace: job.trace, transcript: job.transcript, outcome: "held", detail: "held")
    }

    /// A stop while a task runs, from a whole utterance (`busy`) or a partial (`partialHeard`): cancels the task and drops
    /// the held job.
    private func stopTask(_ job: Job) {
        dropSpeculation()
        executor.draftCard.stop()   // nothing on the card is sent
        executor.answerPanel.close()
        executor.releaseHeldButton()
        if let held = heldJob {
            // Shown as stopped, not dropped: the corner panel must stay clear after a stop (`TaskPanelText`).
            overlay.report(held.id, text: held.transcript, status: .stopped(PipelineText.dropped))
            PipelineLog.utterance(trace: held.trace, transcript: held.transcript, outcome: "dropped", detail: "dropped")
        }
        heldJob = nil
        runner?.cancel()
        activeTask?.cancel()   // the task's row shows "stopped" when the runner unwinds
        overlay.report(job.id, text: job.transcript, status: .stopped(PipelineText.stopping))
        PipelineLog.utterance(trace: job.trace, transcript: job.transcript, outcome: "stop", detail: "stop")
    }

    /// Command mode with the attention word on, and the transcript does not address it (or is only the word).
    private func isUnaddressed(_ transcript: String) -> Bool {
        guard attention.isOn, modeMachine.mode == .command else { return false }
        switch attention.check(transcript) {
        case .notAddressed, .wordOnly: return true
        case .addressed, .off: return false
        }
    }

    /// Shows a job that will never run as dropped on its row.
    private func reportDropped(_ job: Job, log: Bool = true) {
        overlay.report(job.id, text: job.transcript, status: .dropped(PipelineText.dropped))
        if log { PipelineLog.utterance(trace: job.trace, transcript: job.transcript, outcome: "dropped", detail: "dropped") }
    }

    /// The phrase an executed command-mode transcript was taken for when the grammar matched it only approximately.
    private func nearMiss(_ text: String, textFocused: Bool) -> String? {
        var phrase = text
        if case .addressed(let rest) = attention.check(text) { phrase = rest }
        let hit = mergeGrammar.withLock { $0 }.match(phrase, frontmost: frontmostBundleID(), textFocused: textFocused)
        if case .approximate(let near) = hit?.kind { return near }
        return nil
    }

    /// Routes and executes one job. Returns the task to run when it routed to the LLM (logged when the task ends).
    /// `held` marks a job that waited for a task: it gets the longer age limit and a "dropped" HUD when too old.
    private func process(_ job: Job, held: Bool = false, flight: SpeculativeFlight? = nil) async -> PendingTask? {
        if tryItOnly, modeMachine.mode != .command || !SetupTryIt.allows(job.transcript, grammar: mergeGrammar.withLock { $0 },
                                                                         attention: attention, frontmost: frontmostBundleID()) {
            flight?.cancel()
            if job.shown { overlay.report(job.id, text: job.transcript, status: .ignored("")) }
            PipelineLog.utterance(trace: job.trace, transcript: job.transcript, outcome: "ignore(try it)", detail: "ignore(try it)")
            return nil
        }
        var pending = await route(job, held: held, flight: flight)
        pending?.source = job.source
        return pending
    }

    private func route(_ job: Job, held: Bool, flight: SpeculativeFlight?) async -> PendingTask? {
        // Early start's prepared state belongs to a model task only (NH-227).
        var keepPrepared = false
        defer { if !keepPrepared { runner?.dropPrepared() } }
        // A speculative call (plan P1) is used only by a request routed to the model; anything else cancels it.
        var flight = flight
        defer { flight?.cancel() }
        let text = job.transcript
        var trace = job.trace
        let maxAge = held ? Self.heldJobMaxAge : StaleJobPolicy.defaultMaxAge
        // A stop phrase lets go of a held mouse button, with or without a task, even when the job is stale (it keeps
        // the grid up; `cancel` still hides it).
        if attention.isStop(text) { executor.releaseHeldButton() }
        // A near miss of a stop while NoHands speaks, or one spoken during a task that ended before it got here, was a
        // stop (it cut the speech and skipped the voice checks): it never runs as a request.
        if !attention.isStop(text), job.source.isStop(text, attention: attention, busy: job.busy || isBusy) {
            executor.releaseHeldButton()
            if job.shown { overlay.report(job.id, text: text, status: .ignored("")) }
            PipelineLog.utterance(trace: trace, transcript: text, outcome: "stop (near miss)", detail: "stop (near miss)")
            return nil
        }
        if let spoke = trace.speechEnd, StaleJobPolicy.isStale(age: spoke.duration(to: .now), maxAge: maxAge) {
            PipelineLog.warning("busy: skipped (stale) utterance (older than \(maxAge))")
            overlay.report(job.id, text: text, status: .dropped(held ? PipelineText.dropped : PipelineText.skippedBusy))
            return nil
        }
        if await answersPick(job) { return nil }
        lastTranscript = text
        // A stop phrase lets go of a held mouse button, with or without a task (it keeps the grid up; `cancel` still hides it).
        let modeBefore = modeMachine.mode
        // Typed text is a request in every mode (plan U1): it takes command mode's rules below.
        let asCommand = modeBefore == .command || !job.source.dictationTypesIt
        let dryRest = asCommand ? DryRun.strip(text, attention: attention) : nil
        // Edits that name words in the field, and rewrites of the selection, need to know a text field has focus; any
        // other phrase never asks. Dictation types rewrite phrases as words, so only command mode asks for those.
        var textFocused = false
        if ModeMachine.namesTextEdit(dryRest ?? text, attention: attention)
            || (asCommand && ModeMachine.namesRewrite(dryRest ?? text, attention: attention)) {
            let ax = self.ax
            textFocused = await Task.detached { ax.isTextFocused() }.value
        }
        if let dryRest { return dryRun(job, rest: dryRest, textFocused: textFocused) }
        var routing = job.source.dictationTypesIt
            ? modeMachine.route(text, frontmost: frontmostBundleID(), textFocused: textFocused)
            : modeMachine.routeTyped(text, frontmost: frontmostBundleID(), textFocused: textFocused)
        // Words typed in dictation mode are typing, not a command; its own commands ("stop dictating") are commands.
        // A phrase edit with no text field is typed as words, so it is typing too.
        var isCommand = modeBefore != .dictation || !job.source.dictationTypesIt
            || ModeMachine.isDictationCommand(text, attention: attention)
        if modeBefore == .dictation, job.source.dictationTypesIt, case .execute(let actions) = routing,
           case .typeText = actions.first { isCommand = false }
        // A stop phrase with no task running must not start one (held jobs never get here: busy() intercepts them).
        if case .resolveWithLLM(let phrase) = routing, StopWords.isStop(phrase) { routing = .ignore(reason: "stop") }
        if modeMachine.mode != modeBefore { lastTask = nil; sleptByRule = false }   // a mode switch or sleep ends the conversation
        if modeMachine.mode != .command { speaker?.cut() }
        var outcome = PipelineText.summary(routing)                    // public: kinds only
        var detail = PipelineText.summary(routing, detailed: true)     // private: with payloads

        switch routing {
        case .macro(let macro):
            overlay.report(job.id, text: text, status: .heard)
            guard canExecute else {
                overlay.report(job.id, text: text, status: .dropped(PipelineText.cancelled))
                outcome += " (cancelled)"; detail += " (cancelled)"; break
            }
            return PendingTask(id: job.id, goal: macro.name, transcript: text, trace: trace, macro: macro)
        case .ignore(let reason):
            // Nothing on the board (this also keeps sleep silent), unless the merge window already put the words
            // there: that row must not stay "listening".
            if job.shown { overlay.report(job.id, text: text, status: .ignored(reason == "sleeping" ? "asleep" : "")) }
        case .reject(let message):
            overlay.report(job.id, text: text, status: .failed(message))
            recordCommand(CommandLogEntry(date: Date(), phrase: text, resolver: .grammar, steps: [],
                                          outcome: .failed(message), durationMs: 0), source: job.source)
        case .confirm(let held):
            overlay.report(job.id, text: text, status: .heard)
            guard canExecute else {
                overlay.report(job.id, text: text, status: .dropped(PipelineText.cancelled))
                outcome += " (cancelled)"; detail += " (cancelled)"; break
            }
            return PendingTask(id: job.id, goal: held.phrase, transcript: text, trace: trace, confirm: held)
        case .execute(let actions):
            overlay.report(job.id, text: text, status: .heard)
            guard canExecute else {
                overlay.report(job.id, text: text, status: .dropped(PipelineText.cancelled))
                outcome += " (cancelled)"; detail += " (cancelled)"; break
            }
            // A rewrite waits on the model: it runs in the task slot, where a spoken stop can cancel it.
            if actions.count == 1, case .rewriteText(let how) = actions[0] {
                return PendingTask(id: job.id, goal: "", transcript: text, trace: trace, rewrite: how)
            }
            // A near miss ("hide grit" as "hide grid"): the log and the command log say which phrase it was taken for
            // (a grammar phrase, not the speaker's words; NH-191).
            let nearMiss = asCommand ? self.nearMiss(text, textFocused: textFocused) : nil
            let began = Date(), clock = ContinuousClock.now
            let app = ax.frontmostAppName()
            // A reading that names something that is not there (NH-240: "open the website channel" is no app) has run
            // nothing. The one element of that name is clicked; otherwise the model gets the words and the screen.
            var actions = actions
            let ax = self.ax
            var said = text
            if case .addressed(let rest) = attention.check(text) { said = rest }
            let phrase = CommandGrammar.normalize(said)
            var misread = asCommand
                ? Misread.beforeRunning(actions, phrase: phrase, browserInFront: { ax.frontmostIsBrowser() }) : nil
            var failure = misread.map(\.noModelHint)
            if misread == nil {
                failure = await executor.execute(actions, files: .spoken)
                if asCommand, let failure { misread = Misread.afterFailure(actions, failure: failure) }
            }
            if let misread {
                let elements = await executor.lookupElements().elements
                if let element = misread.onScreen(elements), canExecute {
                    PipelineLog.info("misread: \(misread.reading.rawValue), one element has the name")
                    actions = misread.click(element)
                    failure = await executor.execute(actions, files: .spoken)
                } else if runner != nil, canExecute {
                    PipelineLog.info("misread: \(misread.reading.rawValue), asking the model")
                    return PendingTask(id: job.id, goal: phrase.joined(separator: " "), transcript: text, trace: trace,
                                       misread: misread.noting(elements))
                }
            }
            if failure == nil { knownTargets.refresh(after: actions, ax: ax) }
            let offer = failure == nil ? executor.takeFileOffer() : nil
            // An edit moved the caret or the text: "scratch that" no longer matches the screen. Dictation that an edit
            // fell back to typing is the exception, the record is right.
            let typedAsWords = executor.editTypedOtherwise
            if actions.contains(where: { if case .editText = $0 { true } else { false } }), !typedAsWords {
                modeMachine.forgetDictationRecord()
            }
            if let nearMiss { outcome += " (near miss)"; detail += " (near miss of \(nearMiss))" }
            // Dictation typed as the fallback is the speaker's words, not a command: it never goes in the command log.
            if isCommand, !typedAsWords {
                let described = PipelineText.describe(actions) + (nearMiss.map { " (near miss of \"\($0)\")" } ?? "")
                recordCommand(.grammar(date: began, phrase: text, action: described,
                                       failure: failure.map(FileRefusal.redacted),
                                       durationMs: CommandLogEntry.milliseconds(clock.duration(to: .now))), source: job.source)
                remember(text, actions, failure: failure, app: app)
                if failure == nil { onCommandRun?(actions) }
            }
            let reading = executor.takeReadings().first   // "is it playing" answers on the row
            if let failure {
                overlay.report(job.id, text: text, status: .failed(failure))
                outcome += " FAILED"
                detail += " FAILED(\(FileRefusal.redacted(failure)))"
            } else if let offer {
                showPick(of: offer, for: job)
                detail += " (\(offer.count) files)"
            } else {
                let opened = actions.contains { if case .openFile = $0 { true } else { false } }
                // A one-syllable command that ran from other words was probably misheard: teach its longer form (P3).
                let hint = job.source != .speech ? nil : job.heard.map { ShortCommandForms.hint(heard: $0, ranAs: said) }
                    ?? nearMiss.flatMap { ShortCommandForms.hint(heard: said, ranAs: $0) }
                overlay.report(job.id, text: text, status: .done(reading ?? (opened ? "opened" : hint ?? "")))
            }
        case .forgetRoutes(let all):
            overlay.report(job.id, text: text, status: .done(forgetRoutes(all: all)))
        case .memory(let command):
            guard let memory else { overlay.report(job.id, text: text, status: .failed(PipelineText.memoryOff)); break }
            let step = memory.run(command)
            if step.needsYes {
                overlay.report(job.id, text: text, status: .heard)
                return PendingTask(id: job.id, goal: "", transcript: text, trace: trace, memory: command)
            }
            if let panel = step.panel, executor.answerPanel.show(title: MemoryStep.panelTitle, answer: panel) {
                overlay.report(job.id, text: text, status: .done(AnswerPanelContent.rowLine))
            } else if [MemoryStore.unreadableLine, MemoryStore.unwritableLine].contains(step.line) {
                overlay.report(job.id, text: text, status: .failed(step.line))
            } else {
                overlay.report(job.id, text: text, status: .done(step.line))
            }
        case .resolveWithLLM(let phrase):
            var said = text
            if case .addressed(let rest) = attention.check(text) { said = rest }
            if let line = Arithmetic.answer(said) {
                // Spoken arithmetic (NH-397): answered here, with no model, and spoken as an answer is.
                overlay.report(job.id, text: text, status: .done(line))
                _ = speak(line, kind: "answer", always: config.speakAnswers)
                outcome = "arithmetic"; detail = "arithmetic"
                break
            }
            overlay.report(job.id, text: text, status: .heard)
            if runner == nil {
                let hint = noResolverHint()
                overlay.report(job.id, text: text, status: .ignored(hint))
                recordCommand(CommandLogEntry(date: Date(), phrase: text, resolver: .none, steps: [],
                                              outcome: .ignored(hint), durationMs: 0), source: job.source)
                outcome += " (no resolver)"; detail += " (no resolver)"
            } else if !canExecute {
                overlay.report(job.id, text: text, status: .dropped(PipelineText.cancelled))
                outcome += " (cancelled)"; detail += " (cancelled)"
            } else {
                keepPrepared = true
                let speculated = flight
                flight = nil
                return PendingTask(id: job.id, goal: phrase, transcript: text, trace: trace, flight: speculated)
            }
        }

        trace.actionsDone = .now
        PipelineLog.utterance(trace: trace, transcript: text, outcome: outcome, detail: detail)
        publishStatus()
        return nil
    }

    /// "dry run <command>" (NH-393): what `rest` would do goes on the row, and nothing runs. The grammar routes it on a
    /// copy of the mode machine, so a mode phrase switches nothing; a request for the model becomes a dry-run task,
    /// which asks for the first choice only (`runRouted`).
    private func dryRun(_ job: Job, rest: String, textFocused: Bool) -> PendingTask? {
        var machine = modeMachine
        let routing: Routing = rest.isEmpty ? .ignore(reason: "dry run")
            : job.source.dictationTypesIt ? machine.route(rest, frontmost: frontmostBundleID(), textFocused: textFocused)
            : machine.routeTyped(rest, frontmost: frontmostBundleID(), textFocused: textFocused)
        var said = rest
        if case .addressed(let words) = attention.check(rest) { said = words }
        let phrase = nearMiss(rest, textFocused: textFocused) ?? CommandGrammar.normalize(said).joined(separator: " ")
        let status: PromptStatus
        switch routing {
        case .execute(let actions):
            // Outline what a numbered label points at, when the numbers are up; a named element is not looked up.
            if case .labels(let shown) = overlay.state, let outliner = overlay as? any TargetOutlining {
                for n in LabelUse.numbers(actions, overlay: overlay.state).sorted() { if let e = shown[n] { outliner.outline(e.frame) } }
            }
            status = .done(PipelineText.would(phrase))
        case .macro(let macro): status = .done(PipelineText.would("run \(macro.name)"))
        case .confirm(let held): status = .done(PipelineText.would("\(held.phrase), after a yes"))
        case .memory, .forgetRoutes: status = .done(PipelineText.would(phrase))
        case .reject(let message): status = .failed(message)
        case .ignore: status = .ignored(rest.isEmpty ? PipelineText.dryRunEmpty : "")
        case .resolveWithLLM(let goal):
            guard runner != nil else { status = .ignored(noResolverHint()); break }
            overlay.report(job.id, text: job.transcript, status: .heard)
            return PendingTask(id: job.id, goal: goal, transcript: job.transcript, trace: job.trace, dryRun: true)
        }
        showDryRun(id: job.id, text: job.transcript, trace: job.trace, status: status,
                   detail: PipelineText.summary(routing, detailed: true))
        return nil
    }

    /// A dry run's row, spoken line and log line. It ran nothing, so it is not in the command log or History.
    private func showDryRun(id: Int, text: String, trace: LatencyTrace, status: PromptStatus, detail: String) {
        overlay.report(id, text: text, status: status)
        say(.status(status, carriesPrivateText: true), kind: "status", row: id)
        var trace = trace
        trace.actionsDone = .now
        PipelineLog.utterance(trace: trace, transcript: text, outcome: "dry run", detail: "dry run(\(detail))")
        publishStatus()
    }

    /// Runs `first` in `activeTask`, then the held job (if any) inside the same task so it stays serialized; a held
    /// job that routes to the LLM runs as the next task.
    private func startTask(_ first: PendingTask) {
        guard runner != nil || first.rewrite != nil || first.macro != nil || first.confirm != nil || first.memory != nil else { return }
        closePick(.ignored(PipelineText.dropped))
        if first.confirm != nil || first.memory != nil { confirming = true }
        defer { syncBusy() }
        activeTask = Task { [self] in
            var next: PendingTask? = first
            while let pending = next {
                next = nil
                speaker?.cut()   // a new task starts: the last line is old news
                applyPendingRunner()
                if let how = pending.rewrite {
                    await runRewrite(pending, how)
                } else if let held = pending.confirm {
                    await runConfirm(held, pending: pending)
                } else if let command = pending.memory {
                    await runMemoryConfirm(command, pending: pending)
                } else if let macro = pending.macro {
                    await runMacro(macro, pending: pending)
                } else if let runner, pending.misread == nil,
                          LoopChooser.useRouter(runner.config.localTasks, backend: runner.config.effectiveBackend) {
                    next = await runRouted(pending, config: runner.config)
                } else if pending.dryRun {
                    // The task loop chooses each step from the screen it acts on: nothing to show short of running it.
                    showDryRun(id: pending.id, text: pending.transcript, trace: pending.trace,
                               status: .done(PipelineText.would("start a task")), detail: "task")
                } else if let runner {
                    await runTask(pending, runner: runner, pausable: true)
                } else { break }
                pending.flight?.cancel()   // a no-op once `runRouted` has its answer
                applyPendingRunner()
                while next == nil, canExecute, let held = heldJob {
                    heldJob = nil
                    next = await process(held, held: true)   // it waited on purpose: longer limit
                }
            }
            // Still held here means the task was stopped: it must never run (e.g. in the next task).
            let lost = heldJob
            heldJob = nil
            if let lost, !stopped { reportDropped(lost) }
            applyPendingRunner()
            activeTask = nil
            syncBusy()
        }
    }

    /// Runs a rewrite of the selection and shows how it ended on its row. The command log and the logs get counts only:
    /// the selected text and the answer are model input and output the user has not read.
    private func runRewrite(_ pending: PendingTask, _ how: RewriteInstruction) async {
        let id = pending.id, text = pending.transcript
        executor.onRewriteStart = { [weak self] in self?.overlay.report(id, text: text, status: .running(PipelineText.rewriting)) }
        let began = Date(), clock = ContinuousClock.now
        let failure = await executor.execute([.rewriteText(how)])
        executor.onRewriteStart = nil
        let report = executor.takeRewrite()
        let durationMs = CommandLogEntry.milliseconds(clock.duration(to: .now))
        let result: CommandLogEntry.Outcome
        let kind: String
        if failure == ActionExecutor.cancelled {
            overlay.report(id, text: text, status: .stopped(PipelineText.stopped))
            result = .stopped; kind = "stopped"
        } else if let failure {
            overlay.report(id, text: text, status: .failed(failure))
            say(.status(.failed(failure), carriesPrivateText: true), kind: "status", row: id)
            result = .failed(failure); kind = "failed"
        } else {
            let preview = PromptStatus.done(report?.preview ?? "")
            overlay.report(id, text: text, status: preview)
            say(.status(preview, carriesPrivateText: true), kind: "status", row: id)   // the rewritten text is private
            result = .done; kind = "done"
        }
        let action = report.map { "rewrote \($0.from) → \($0.to) characters" } ?? "rewrite \(how.kind)"
        recordCommand(CommandLogEntry(date: began, phrase: text, resolver: .grammar,
                                      steps: [.init(number: 1, action: action, result: result, startedAt: began, durationMs: durationMs)],
                                      outcome: result, durationMs: durationMs), source: pending.source)
        var trace = pending.trace
        trace.actionsDone = .now
        PipelineLog.utterance(trace: trace, transcript: text, outcome: "rewrite(\(how.kind), \(kind))", detail: "rewrite(\(how.kind), \(kind)) \(action)")
        publishStatus()
    }

    /// `row` is the words on the prompt's row when they are not `pending.transcript` (a macro step: the row shows the
    /// macro's name, the log the step); `relabel` rewrites each line the runner reports, nil hides it.
    /// `pausable`: a spoken task (not a macro step), which a takeover pauses in the conversation loop (NH-227).
    @discardableResult
    private func runTask(_ pending: PendingTask, runner: TaskRunner, row: String? = nil, pausable: Bool = false,
                         relabel: @escaping (PromptStatus) -> PromptStatus? = { $0 }) async -> TaskOutcome {
        // The runner's step and finish lines go on this prompt's row.
        let id = pending.id, text = row ?? pending.transcript
        runner.onStatus = { [weak self, weak runner] status in
            guard let shown = relabel(status), let self else { return }
            self.overlay.report(id, text: text, status: shown)
            self.say(.status(shown, carriesPrivateText: runner?.readText ?? true), kind: "status", row: id)
        }
        runner.onPrompt = { [weak self] cue in self?.say(cue, kind: "prompt") }
        runner.onTrail = { [weak self] trail in self?.overlay.report(id, trail: trail) }
        let kind = resolverKind
        _ = await runner.takeUsage()   // a cancelled earlier task's calls must not count here
        let began = Date(), clock = ContinuousClock.now
        let earlier = FollowUp.memory(lastTask, endedAt: lastTaskEnded, now: .now, windowMs: config.followUpWindowMs, goal: pending.goal)
        let before = recentCommands
        // Only the Claude conversation sends these (D5); the local loop ignores them.
        let remembered = memory?.book().promptLines ?? []
        let app = ax.frontmostAppName()
        let generation = runnerGeneration, stops = stopGeneration
        tookOver = false
        steeredJob = nil
        let mode = modeMachine.mode
        let outcome: TaskOutcome
        if pausable {
            outcome = await watchingTask(row: id, text: text, runner: runner) {
                await runner.run(goal: pending.goal, mode: mode, earlier: earlier, recent: before, misread: pending.misread,
                                 memory: remembered)
            }
        } else {
            outcome = await executor.watchingForTakeover(row: id, text: text, stop: { [weak self] in
                self?.tookOver = true   // the watch calls this only when the user took over
                runner.cancel()
            }) {
                await runner.run(goal: pending.goal, mode: mode, earlier: earlier, recent: before, misread: pending.misread,
                                 memory: remembered)
            }
        }
        // Words added to the task that it ended before sending (its reply in flight was the last): held, to run next,
        // as before NH-227. Never after a stop.
        if !runner.steered.isEmpty, outcome != .stopped, stops == stopGeneration, let job = steeredJob,
           heldJob.map({ ($0.trace.speechEnd ?? .now) < (job.trace.speechEnd ?? .now) }) ?? true { hold(job) }
        runner.steered = []
        steeredJob = nil
        if generation != runnerGeneration || stops != stopGeneration {
            lastTask = nil   // a backend switch or a pause during the run ends the conversation
        } else if let kept = runner.lastTask {
            lastTask = kept; lastTaskEnded = .now
            remember(.task(goal: pending.goal, steps: runner.stepsRun, result: kept.result, app: app ?? ""))
        } else if earlier == nil {
            lastTask = nil   // a new request that was ignored or failed replaces the old memory; a follow-up leaves it (and its end time)
        }
        recordTask(pending, runner: runner, outcome: outcome, kind: kind, began: began,
                   durationMs: CommandLogEntry.milliseconds(clock.duration(to: .now)), usage: await runner.takeUsage())
        runner.onStatus = nil
        runner.onPrompt = nil
        runner.onTrail = nil
        let sessionUsage = ClaudeUsageMeter.shared.total
        if kind == .claude, sessionUsage.calls > 0 { PipelineLog.info("claude: session \(sessionUsage.logFragment)") }
        lastTaskOutcome = outcome
        var trace = pending.trace
        trace.actionsDone = .now
        let steps = runner.stepsRun
        // Each step's settle wait in ms ("settle=120+300+90"); numbers only, so it is safe in the public field.
        let settle = runner.settleTimes.isEmpty ? "" : ", settle=" + runner.settleTimes.map(String.init).joined(separator: "+")
        PipelineLog.utterance(trace: trace, transcript: pending.transcript,
                              outcome: "task(\(Self.kind(outcome)), steps=\(steps)\(settle))",
                              detail: "task(\(Self.kind(outcome, detailed: true)), steps=\(steps)\(settle))")
        publishStatus()
        return outcome
    }

    /// Holds a fixed phrase marked as asking first until a spoken yes, in the task slot. Only a yes runs it; any other
    /// reply, 30 s of silence and a stop drop it. Each ending is one row and one command-log entry.
    private func runConfirm(_ held: HeldPhrase, pending: PendingTask) async {
        let id = pending.id, text = pending.transcript
        overlay.report(id, text: text, status: .running(PipelineText.sayYes(to: held.phrase)))
        say(.confirm(verb: held.phrase), kind: "confirm")
        let began = Date(), clock = ContinuousClock.now
        let result = await awaitConfirm()
        var status: PromptStatus
        var logged: CommandLogEntry.Outcome
        var kind: String
        var ran = false   // the phrase went to the executor: its log entry is a grammar command
        switch result {
        case .stopped:
            status = .stopped(PipelineText.stopped); logged = .stopped; kind = "stopped"
        case .no:
            status = .dropped(PipelineText.notConfirmed); logged = .ignored(PipelineText.notConfirmed); kind = "dropped"
        case .timeout:
            status = .dropped(PipelineText.noYes); logged = .ignored(PipelineText.noYes); kind = "dropped"
        case .yes:
            var failure = notInFront(held)
            if failure == nil {
                if canExecute {
                    ran = true
                    let app = ax.frontmostAppName()
                    failure = await executor.execute(held.actions, files: .spoken)
                    remember(text, held.actions, failure: failure, app: app)
                } else { failure = ActionExecutor.cancelled }
            }
            if failure == ActionExecutor.cancelled {
                status = .stopped(PipelineText.stopped); logged = .stopped; kind = "stopped"
            } else if let failure {
                status = .failed(failure); logged = .failed(failure); kind = "failed"
            } else {
                status = .done(executor.takeReadings().first ?? ""); logged = .done; kind = "done"
            }
        }
        overlay.report(id, text: text, status: status)
        say(.status(status, carriesPrivateText: false), kind: "status", row: id)
        let durationMs = CommandLogEntry.milliseconds(clock.duration(to: .now))
        if ran, logged != .stopped {
            var failure: String?
            if case .failed(let why) = logged { failure = FileRefusal.redacted(why) }
            recordCommand(.grammar(date: began, phrase: text, action: PipelineText.describe(held.actions), failure: failure,
                                   durationMs: durationMs), source: pending.source)
        } else {
            recordCommand(CommandLogEntry(date: began, phrase: text, resolver: .grammar, steps: [], outcome: logged,
                                          durationMs: durationMs), source: pending.source)
        }
        var trace = pending.trace
        trace.actionsDone = .now
        PipelineLog.utterance(trace: trace, transcript: text, outcome: "confirm(\(kind))", detail: "confirm(\(held.phrase), \(kind))")
        publishStatus()
    }

    /// Waits for the next utterance (`busy()` hands it over), the timeout or the task's cancellation, whichever is
    /// first. A cancelled task never gets a yes.
    private func awaitConfirm() async -> ConfirmResult {
        confirming = true
        defer { confirming = false; confirmEarlyAnswer = nil }
        guard canExecute else { return .stopped }
        if let early = confirmEarlyAnswer { return early }
        confirmWaitID += 1
        let id = confirmWaitID
        let timeout = confirmTimeout
        var timer: Task<Void, Never>?
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (wait: CheckedContinuation<ConfirmResult, Never>) in
                confirmWait = ConfirmWait(id: id, wait: wait)
                timer = Task { @MainActor [weak self] in
                    await AnswerTimer.wait(timeout, line: { [weak self] in self?.speaker?.current })
                    self?.endConfirmWait(.timeout, id: id)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.endConfirmWait(.stopped, id: id) }
        }
        timer?.cancel()
        return canExecute ? result : .stopped
    }

    private func endConfirmWait(_ result: ConfirmResult, id: Int? = nil) {
        guard let current = confirmWait else {
            if id == nil, confirming, confirmEarlyAnswer == nil { confirmEarlyAnswer = result }
            return
        }
        guard id == nil || id == current.id else { return }
        confirmWait = nil
        current.wait.resume(returning: result)
    }

    /// Why a held pack phrase must not run: its app is no longer the one in front. nil when it may.
    private func notInFront(_ held: HeldPhrase) -> String? {
        guard let bundleID = held.bundleID, frontmostBundleID() != bundleID else { return nil }
        let name = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == bundleID }?.localizedName
            ?? bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        return "\(name) is no longer in front: say it again"
    }

    /// Runs a macro's steps in order on one row, inside `activeTask`: a stop reaches it through `busy()` like any task.
    /// The first step that fails, is not understood, changes the mode or is stopped ends it.
    private func runMacro(_ macro: Macro, pending: PendingTask) async {
        let id = pending.id, text = pending.transcript, total = macro.steps.count
        func at(_ n: Int, _ detail: String) -> String { "step \(n) of \(total) · \(detail)" }
        var result = PromptStatus.done("done · \(total) steps")
        var sawText = false   // a step read text the user did not say: the finish line is private
        for (index, step) in macro.steps.enumerated() {
            let n = index + 1
            guard canExecute else { result = .stopped("stopped at step \(n) of \(total)"); break }
            overlay.report(id, text: text, status: .running(at(n, step)))
            var textFocused = false
            if ModeMachine.namesTextEdit(step) {
                let ax = self.ax
                textFocused = await Task.detached { ax.isTextFocused() }.value
            }
            let phrase = "\(macro.name) › \(step)"
            let routing = modeMachine.routeStep(step, frontmost: frontmostBundleID(),
                                                textFocused: textFocused)
            var failure: String?
            switch routing {
            case .execute(let actions):
                if actions.contains(where: \.readsText) { sawText = true }
                let began = Date(), clock = ContinuousClock.now
                let app = ax.frontmostAppName()
                failure = await executor.execute(actions, files: .macro)
                remember(phrase, actions, failure: failure, app: app)
                recordCommand(.grammar(date: began, phrase: phrase, action: PipelineText.describe(actions),
                                       failure: failure.map(FileRefusal.redacted),
                                       durationMs: CommandLogEntry.milliseconds(clock.duration(to: .now))), source: pending.source)
                _ = executor.takeReadings()   // a reading ("is it playing") belongs to this step, not the next spoken command
                if failure == nil, n < total { try? await Task.sleep(for: macroStepPause) }
            case .resolveWithLLM(let goal):
                if let runner {
                    var task = pending
                    task.goal = goal; task.transcript = phrase; task.macro = nil
                    let outcome = await runTask(task, runner: runner, row: text) { status in
                        if case .running(let detail) = status { .running(at(n, detail)) } else { nil }
                    }
                    if runner.readText { sawText = true }
                    switch outcome {
                    case .done: break
                    case .stopped where tookOver: failure = UserTakeover.tookOver
                    case .stopped: failure = ActionExecutor.cancelled
                    case .stuck(let why), .failed(let why): failure = why
                    case .ignored: failure = PipelineText.didntCatch
                    }
                } else {
                    failure = noResolverHint()
                }
            case .reject(let message): failure = message
            case .forgetRoutes(let all): _ = forgetRoutes(all: all)
            case .memory: failure = PipelineText.didntCatch   // never a macro step: `routeStep` does not match them
            case .confirm(let held):
                overlay.report(id, text: text, status: .running(at(n, PipelineText.sayYes(to: held.phrase))))
                say(.confirm(verb: held.phrase), kind: "confirm")
                switch await awaitConfirm() {
                case .stopped: failure = ActionExecutor.cancelled
                case .no, .timeout: failure = PipelineText.notConfirmed
                case .yes:
                    failure = notInFront(held)
                    if failure == nil, canExecute {
                        let began = Date(), clock = ContinuousClock.now
                        let app = ax.frontmostAppName()
                        failure = await executor.execute(held.actions, files: .macro)
                        remember(phrase, held.actions, failure: failure, app: app)
                        recordCommand(.grammar(date: began, phrase: phrase, action: PipelineText.describe(held.actions),
                                               failure: failure.map(FileRefusal.redacted),
                                               durationMs: CommandLogEntry.milliseconds(clock.duration(to: .now))), source: pending.source)
                        _ = executor.takeReadings()
                        if failure == nil, n < total { try? await Task.sleep(for: macroStepPause) }
                    }
                }
            case .ignore, .macro: failure = PipelineText.didntCatch
            }
            if let failure {
                let ended = failure == ActionExecutor.cancelled || !canExecute
                // The user took over a model step: the row says so, as for a task (NH-195).
                result = failure == UserTakeover.tookOver ? .stopped(failure)
                    : ended ? .stopped("stopped at step \(n) of \(total)") : .failed(at(n, failure))
                break
            }
            if modeMachine.mode != .command { lastTask = nil; result = .failed(at(n, "changed mode")); break }
        }
        overlay.report(id, text: text, status: result)
        say(.status(result, carriesPrivateText: sawText), kind: "status", row: id)
        let kind: String
        switch result {
        case .done: kind = "done"
        case .stopped: kind = "stopped"
        default: kind = "failed"
        }
        var trace = pending.trace
        trace.actionsDone = .now
        PipelineLog.utterance(trace: trace, transcript: text, outcome: "macro(\(kind))", detail: "macro(\(result.text))")
        publishStatus()
    }

    /// "forget everything" (plan S9) after its spoken yes; anything else leaves memory as it was.
    private func runMemoryConfirm(_ command: MemoryCommand, pending: PendingTask) async {
        overlay.report(pending.id, text: pending.transcript, status: .running(MemoryStep.askAllLine))
        say(.question(MemoryStep.askAllLine), kind: "confirm")
        let status: PromptStatus
        switch await awaitConfirm() {
        case .yes:
            let line = memory?.run(command, confirmed: true).line ?? PipelineText.memoryOff
            status = line == MemoryStep.forgotAllLine ? .done(line) : .failed(line)
        case .stopped: status = .stopped(PipelineText.stopped)
        case .no: status = .dropped(PipelineText.notConfirmed)
        case .timeout: status = .dropped(PipelineText.noYes)
        }
        overlay.report(pending.id, text: pending.transcript, status: status)
        var trace = pending.trace
        trace.actionsDone = .now
        PipelineLog.utterance(trace: trace, transcript: pending.transcript, outcome: "memory", detail: "memory(forget everything)")
        publishStatus()
    }

    /// "Forget that route" drops the route the last task was hinted with and the one it saved; "forget all routes" empties
    /// the store. Returns the row's text. The file is rewritten in the background.
    private func forgetRoutes(all: Bool) -> String {
        let dropped = runner?.takeRoutesToForget() ?? []
        if all {
            routes?.removeAll()
            return "forgot all routes"
        }
        return routes?.remove(dropped) == true ? "forgot that route" : "no route to forget"
    }

    // MARK: - File list (NH-58)

    /// Shows the hits as numbered rows under the prompt and waits for a number. The row keeps its place on the board.
    private func showPick(of ranked: [FileHit], for job: Job) {
        let pick = FilePick(ranked: ranked, rowID: job.id, timeout: pickTimeout)
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(until: pick.deadline, clock: .continuous)
            guard !Task.isCancelled, self?.openPick?.pick.rowID == pick.rowID else { return }
            self?.closePick(.ignored(PipelineText.noPick))
        }
        openPick = OpenPick(pick: pick, text: job.transcript, timer: timer)
        overlay.report(job.id, trail: pick.trail)
        overlay.report(job.id, text: job.transcript, status: .running(pick.prompt))
    }

    /// Takes the open list away and clears its rows from the corner panel; the caller reports how it ended.
    private func takePick() -> OpenPick? {
        guard let taken = openPick else { return nil }
        taken.timer.cancel()
        openPick = nil
        overlay.report(taken.pick.rowID, trail: TaskTrail(maxSteps: 0))
        return taken
    }

    private func closePick(_ status: PromptStatus) {
        guard let taken = takePick() else { return }
        overlay.report(taken.pick.rowID, text: taken.text, status: status)
    }

    /// True when the utterance was the answer to an open file list, or stray speech the list ignores. A stop phrase
    /// closes the list and goes on to the normal stop path (false); so does anything that is not a number.
    private func answersPick(_ job: Job) async -> Bool {
        guard let current = openPick else { return false }
        let text = job.transcript
        // A stop is checked first, never read as a number, and never gated by the attention word.
        if attention.isStop(text) { closePick(.stopped(PipelineText.cancelled)); return false }
        if .now >= current.pick.deadline { closePick(.ignored(PipelineText.noPick)); return false }
        if isUnaddressed(text) {
            if job.shown { overlay.report(job.id, text: text, status: .ignored("")) }
            PipelineLog.utterance(trace: job.trace, transcript: text, outcome: "ignore(not addressed)", detail: "ignore(not addressed)")
            return true
        }
        var reply = text
        if case .addressed(let rest) = attention.check(text) { reply = rest }
        switch current.pick.reply(reply) {
        case .cancel:
            closePick(.stopped(PipelineText.cancelled))
            return false
        case .passThrough:
            closePick(.ignored(PipelineText.dropped))
            return false
        case .retry:
            overlay.report(job.id, text: text, status: .ignored(current.pick.retryPrompt))
            overlay.report(current.pick.rowID, text: current.text, status: .running(current.pick.retryPrompt))
            PipelineLog.utterance(trace: job.trace, transcript: text, outcome: "pick(retry)", detail: "pick(retry)")
            return true
        case .open(let index):
            _ = takePick()
            overlay.report(job.id, text: text, status: .heard)
            guard canExecute else {
                overlay.report(job.id, text: text, status: .dropped(PipelineText.cancelled))
                overlay.report(current.pick.rowID, text: current.text, status: .stopped(PipelineText.cancelled))
                return true
            }
            let began = Date(), clock = ContinuousClock.now
            let failure = await executor.openPicked(current.pick.hits[index])
            recordCommand(.grammar(date: began, phrase: text, action: "open file pick \(index + 1)",
                                   failure: failure.map(FileRefusal.redacted),
                                   durationMs: CommandLogEntry.milliseconds(clock.duration(to: .now))), source: job.source)
            let shown: PromptStatus = failure.map { .failed($0) } ?? .done("opened")
            overlay.report(job.id, text: text, status: shown)
            overlay.report(current.pick.rowID, text: current.text, status: shown)
            let outcome = failure == nil ? "pick(open)" : "pick(open) FAILED"
            PipelineLog.utterance(trace: job.trace, transcript: text, outcome: outcome, detail: outcome)
            publishStatus()
            return true
        }
    }

    /// A typed request is marked in the log; the corrections log sees it, and skips it (`Correction.detect`).
    private func recordCommand(_ entry: CommandLogEntry, source: EntrySource = .speech) {
        var entry = entry
        if !source.countsAsSpeech { entry.typed = true }
        commandLog?.append(entry)
        corrections?.observe(entry)
    }

    /// Keeps a grammar command in the recent memory (NH-235): its words (not when they are text it typed), what ran
    /// and how it ended, with file names cleared from a failure as in the command log.
    private func remember(_ phrase: String, _ actions: [Action], failure: String?, app: String?) {
        remember(.grammar(phrase: phrase, actions: actions, failure: failure.map(FileRefusal.redacted), app: app ?? ""),
                 watch: SettlePolicy.for(actions) == .full)
    }

    /// Keeps `command` and, after one that may have loaded something (`watch`), reads the tab strip in the background:
    /// tabs that opened go on the command as what it caused.
    private func remember(_ command: RecentCommand, watch: Bool = true) {
        guard config.recentMemory else { return }
        let id = recent.record(command, at: .now)
        if watch { executor.watchTabs { [weak self] titles in self?.recent.opened(tabs: titles, after: id) } }
    }

    /// Writes the finished task into the command log: its steps with times, how it ended and its Claude tokens.
    /// The file write is not awaited.
    private func recordTask(_ pending: PendingTask, runner: TaskRunner, outcome: TaskOutcome,
                            kind: CommandLogEntry.Resolver, began: Date, durationMs: Int, usage: [ClaudeUsage]) {
        guard commandLog != nil || corrections != nil else { return }
        let ended: CommandLogEntry.Outcome
        switch outcome {
        case .done: ended = .done
        case .stuck(let why), .failed(let why): ended = .failed(why)
        case .ignored: ended = .ignored("")
        case .stopped: ended = .stopped
        }
        recordCommand(.fromTrail(runner.currentTrail, date: began, phrase: pending.transcript, resolver: kind,
                                 outcome: ended, durationMs: durationMs, usage: .sum(usage), endedAt: Date()), source: pending.source)
    }

    /// The local backend's answer to a request the grammar did not match (L2): one router call, then one step. It runs
    /// in the task slot, so a spoken stop cancels the call at once (`stopTask` cancels `activeTask`, which cancels the
    /// request). Returns what a chosen command routed to when that needs the task slot itself (a phrase that asks
    /// first, a rewrite).
    private func runRouted(_ pending: PendingTask, config: AppConfig) async -> PendingTask? {
        let id = pending.id, text = pending.transcript
        var config = config
        var said = text
        if case .addressed(let rest) = attention.check(text) { said = rest }
        if pending.dryRun { said = DryRun.strip(said) ?? said }
        // A route compiled from a task finished before, on Claude or locally, replays here with no model (plan L9).
        // Only now, after the end of speech: a speculative start (P1) runs the router call alone, never a replay.
        // A dry run skips it and shows the router's choice.
        if pending.misread == nil, !pending.dryRun, TeachRequest.topic(said) == nil, let runner {
            switch await replayRoute(pending, goal: said, runner: runner) {
            case .ended: return nil
            // It stopped short and acted: a hand-off from here must not replay the same route again.
            case .handedOver(let steps) where steps > 0: config.routeReplay = false
            case .handedOver, .none: break
            }
            if !canExecute {
                overlay.report(id, text: text, status: .stopped(PipelineText.stopped))
                return nil
            }
        }
        let began = Date(), clock = ContinuousClock.now
        // A teach request (plan U2) is shown, never done: the router only acts, so it goes to Claude's agent or gets a
        // line, and no local step runs.
        if TeachRequest.topic(said) != nil {
            if let status = await nothingLocalCanDo(pending, config: config) {
                finishRouted(pending, status: status, kind: "teach", began: began, clock: clock)
            }
            return nil
        }
        overlay.report(id, text: text, status: .running(PipelineText.routing))
        var request = RouterRequest(say: said, app: ax.frontmostAppName() ?? "Finder",
                                    grammar: mergeGrammar.withLock { $0 }, frontmost: frontmostBundleID())
        request.unsure = UnsureWord.line(unsureWords.withLock { $0 }, said: said)
        let result: RouterResult
        do {
            var routed: RouterResult
            if let flight = pending.flight, flight.answers(request) {
                // The call started at the pause on these same words (plan P1): its answer, in flight or back already.
                PipelineLog.info("speculative start: router answer reused")
                routed = try await flight.result()
            } else {
                pending.flight?.cancel()
                routed = try request.decode(try await routerModel(config).run(request.prompt))
            }
            if routed == .plansChain {
                // A chain (L4): a second call plans its steps.
                overlay.report(id, text: text, status: .running(PipelineText.routing))
                routed = try request.decodePlan(try await routerModel(config).run(request.planPrompt))
            }
            result = routed
        } catch {
            // No local model running or installed: on `auto` with a key that is something the local side cannot do.
            if Self.noLocalModel(error), case .claude = ClaudeHandoff.decide(config), canExecute {
                if let status = await nothingLocalCanDo(pending, config: config) {
                    finishRouted(pending, status: status, kind: "not-supported", began: began, clock: clock)
                }
                return nil
            }
            let line = (error as? IntentError).map(PipelineText.hud(for:)) ?? PipelineText.didntCatch
            let status: PromptStatus = line.map { .failed($0) } ?? .stopped(PipelineText.stopped)
            finishRouted(pending, status: status, kind: line == nil ? "stopped" : "failed", began: began, clock: clock)
            return nil
        }
        if !canExecute {
            finishRouted(pending, status: .stopped(PipelineText.stopped), kind: "stopped", began: began, clock: clock)
            return nil
        }
        // A dry run stops at the router's choice. A short task chooses from the screen as it acts, so it only says so.
        if pending.dryRun {
            var line = PipelineText.would(RouterStep.from(result))
            if case .notSupported = result, config.shortTasks, ShortTaskGate.mayTry(said) { line = PipelineText.would("try the app's menus") }
            if let line {
                showDryRun(id: id, text: text, trace: pending.trace, status: .done(line), detail: "router")
                return nil
            }
        }
        // No skill fits: the front app's own menus and controls may (L8), unless the request must never be guessed at.
        if case .notSupported = result, config.shortTasks, ShortTaskGate.mayTry(said), let runner {
            if let status = await runShortTask(pending, request: said, runner: runner, config: config) {
                finishRouted(pending, status: status, kind: "short-task", began: began, clock: clock)
            }
            return nil
        }
        let step = RouterStep.from(result)
        switch step {
        case .nothing:
            overlay.report(id, text: text, status: .ignored(""))
            var trace = pending.trace
            trace.actionsDone = .now
            PipelineLog.utterance(trace: trace, transcript: text, outcome: "router(ignore)", detail: "router(ignore)")
            return nil
        case .tell(let line):
            finishRouted(pending, status: .failed(line), kind: "tell", began: began, clock: clock)
        case .notSupported, .planChain:
            // `planChain` here: the planner answered with another plan, which nothing runs.
            if let status = await nothingLocalCanDo(pending, config: config) {
                finishRouted(pending, status: status, kind: "not-supported", began: began, clock: clock)
            }
        case .write(let body, let wording, let call):
            let status = await runWriter(pending, request: said, body: body, wording: wording, call: call, config: config)
            finishRouted(pending, status: status, kind: "write", began: began, clock: clock)
        case .runChain(let chain):
            let status = await runChain(chain, said: said, row: id, text: text, config: config)
            finishRouted(pending, status: status, kind: "chain(\(chain.steps.map(\.skill).joined(separator: ",")))",
                         began: began, clock: clock)
        case .runSkill(let call) where Writer.needsRecipient(call):
            // A literal send names a person: the writer's flow resolves them and shows the draft, and writes nothing.
            let status = await runWriter(pending, request: said, body: call.text("body") ?? "", wording: "literal", call: call,
                                         config: config)
            finishRouted(pending, status: status, kind: "skill(\(call.name))", began: began, clock: clock)
        case .runSkill(let call):
            // The router is a model: a skill that is a guarded action (`app.quit`) needs the words a model step does.
            if let blocked = ShortcutGuard.blocked([.skill(call)], goal: said) {
                finishRouted(pending, status: .failed(blocked), kind: "skill(\(call.name))", began: began, clock: clock)
                return nil
            }
            overlay.report(id, text: text, status: .running(PipelineText.working))
            let (status, answered) = await runRoutedSkill(call, said: said, row: id, text: text)
            finishRouted(pending, status: status, kind: answered ? "answer(\(call.name))" : "skill(\(call.name))",
                         began: began, clock: clock, speak: !answered)
        case .runCommand(let phrase):
            // As if the user had said the phrase: the grammar's own guards, near-miss rules and asking first apply.
            // The attention word goes first when one is set, as the user had addressed this request.
            let addressed = attention.address(phrase)
            let next = await process(Job(id: id, transcript: addressed, trace: pending.trace, shown: true, source: pending.source,
                                         heard: said))
            guard let next else { return nil }
            if next.rewrite != nil || next.macro != nil || next.confirm != nil { return next }
            // Never a second model request: a phrase the grammar could not run ends here.
            overlay.report(id, text: next.transcript, status: .failed(PipelineText.didntCatch))
            return nil
        }
        return nil
    }

    /// Replays a saved route for `goal` on the local path (plan L9), on the row, in the task slot: a stop cancels it.
    /// Every step goes through the runner's guards and checks; nothing asks a model. Logged and recorded only when the
    /// replay ended the request.
    private func replayRoute(_ pending: PendingTask, goal: String, runner: TaskRunner) async -> TaskRunner.LocalReplay {
        guard runner.mayReplay(goal: goal) else { return .none }
        let id = pending.id, text = pending.transcript
        runner.onStatus = { [weak self] status in
            self?.overlay.report(id, text: text, status: status)
            self?.say(.status(status, carriesPrivateText: true), kind: "status", row: id)
        }
        runner.onPrompt = { [weak self] cue in self?.say(cue, kind: "prompt") }
        defer { runner.onStatus = nil; runner.onPrompt = nil }
        let began = Date(), clock = ContinuousClock.now
        let end = await runner.replayRoute(goal: goal, mode: modeMachine.mode)
        guard case .ended(let outcome) = end else { return end }
        let durationMs = CommandLogEntry.milliseconds(clock.duration(to: .now))
        recordTask(pending, runner: runner, outcome: outcome, kind: .grammar, began: began, durationMs: durationMs, usage: [])
        var trace = pending.trace
        trace.actionsDone = .now
        PipelineLog.utterance(trace: trace, transcript: text, outcome: "route(\(Self.kind(outcome)), steps=\(runner.stepsRun))",
                              detail: "route(\(Self.kind(outcome, detailed: true)), steps=\(runner.stepsRun))")
        publishStatus()
        return end
    }

    /// A short task (L8) in the task slot: the runner observes and acts through the task guards, the router's model
    /// chooses. A stop cancels the runner and the call. Nothing that fits ends as `nothingLocalCanDo`; nil when that
    /// ran a Claude task, which reports its own row.
    private func runShortTask(_ pending: PendingTask, request: String, runner: TaskRunner, config: AppConfig) async -> PromptStatus? {
        let id = pending.id, text = pending.transcript
        overlay.report(id, text: text, status: .running(PipelineText.shortTaskLooking))
        runner.onStatus = { [weak self] status in self?.overlay.report(id, text: text, status: status) }
        runner.onPrompt = { [weak self] cue in self?.say(cue, kind: "prompt") }
        defer { runner.onStatus = nil; runner.onPrompt = nil }
        let model = routerModel(config)
        do {
            switch try await runner.runShortTask(request: request, mode: modeMachine.mode, choose: { try await model.run($0) }) {
            case .done(let line): return .done(line)
            case .failed(let line): return .failed(line)
            case .stopped(let line): return .stopped(line ?? PipelineText.stopped)
            case .notSupported:
                runner.onStatus = nil; runner.onPrompt = nil
                return await nothingLocalCanDo(pending, config: config)
            }
        } catch {
            if Task.isCancelled || !canExecute { return .stopped(PipelineText.stopped) }
            if let e = error as? IntentError { return PipelineText.hud(for: e).map { .failed($0) } ?? .stopped(PipelineText.stopped) }
            return .failed(PipelineText.didntCatch)
        }
    }

    /// The one answer for a request nothing on the Mac can do: no skill, no command and no menu item fits, or no local
    /// model runs. `ClaudeHandoff.decide` says whether it goes to Claude (L6): `auto` with a key runs it as a Claude
    /// task, where the task guards hold (a guarded press the words did not name waits for a yes; a skill that deletes
    /// or pays always does). Otherwise one line names what would enable it. Returns the row's status, or nil when a
    /// Claude task ran and reported its own row.
    nonisolated static func noLocalModel(_ error: any Error) -> Bool {
        switch error {
        case IntentError.localUnavailable, IntentError.modelMissing: true
        default: false
        }
    }

    private func nothingLocalCanDo(_ pending: PendingTask, config: AppConfig) async -> PromptStatus? {
        switch ClaudeHandoff.decide(config) {
        case .tell(let line):
            return .failed(line)
        case .claude(let claude):
            guard canExecute else { return .stopped(PipelineText.stopped) }
            if pending.dryRun { return .done(PipelineText.would("hand it to Claude")) }
            guard let resolver = handoffResolver(config), let local = runner else { return .failed(ClaudeHandoff.localOnlyLine) }
            let handoff = TaskRunner(config: claude, resolver: resolver, executor: executor,
                                     observer: local.observer.capped(claude.observedElementCap), overlay: overlay, harness: harness,
                                     screenshots: claude.visionEnabled ? WindowScreenshotter(ax: ax) : nil, routes: routes)
            handoff.packs = packs
            handoff.memory = memory
            PipelineLog.info("router: handed to Claude")
            // The Claude runner is the running one for the task's length: a stop, an answer it asks for and added
            // words reach it. A backend switch meanwhile waits in `pendingRunner`, as for any task.
            let kind = resolverKind
            runner = handoff
            resolverKind = .claude
            await runTask(pending, runner: handoff, pausable: true)
            resolverKind = kind
            if runner === handoff { runner = local }
            return nil
        }
    }

    /// The writer (L3, `WriterFlow`): text the user asked NoHands to compose (`write_only`, or a skill whose `wording`
    /// is `reported`), and any send that names a person. Runs in the task slot: a stop cancels every stage.
    private func runWriter(_ pending: PendingTask, request: String, body: String, wording: String, call: SkillCall?,
                           config: AppConfig) async -> PromptStatus {
        let id = pending.id, text = pending.transcript
        let flow = makeWriterFlow(config)
        flow.onProgress = { [weak self] line in self?.overlay.report(id, text: text, status: .running(line)) }
        switch await flow.run(request: request, body: body, wording: wording, call: call) {
        case .done(let line): return .done(line)
        case .failed(let line): return .failed(line)
        case .stopped: return .stopped(PipelineText.stopped)
        }
    }

    /// The writer's flow on the pipeline's skills, draft card, models and memory; a question goes to the user by voice.
    func makeWriterFlow(_ config: AppConfig) -> WriterFlow {
        WriterFlow(skills: executor.skills, card: skillConsent, writer: writerModel(config), memory: memory,
                   writing: config.writingInstructions,
                   ask: { [weak self] line in await self?.askUser(line) },
                   type: { [weak self] words in await self?.executor.execute(WriterFlow.typing(words)) })
    }

    /// Speaks a question (which person) and waits for the spoken answer, which `busy` hands to `writerAnswer`; nil on a
    /// stop or no answer.
    func askUser(_ line: String) async -> String? {
        say(.question(line), kind: "prompt")
        return await writerAnswer.next(timeout: confirmTimeout)
    }

    /// The row, the spoken line, the command log and the log line for a routed request that ran no grammar command.
    /// `speak` false: the answer panel speaks for itself (`answerShown`).
    private func finishRouted(_ pending: PendingTask, status: PromptStatus, kind: String, began: Date,
                              clock: ContinuousClock.Instant, speak: Bool = true) {
        overlay.report(pending.id, text: pending.transcript, status: status)
        if speak { say(.status(status, carriesPrivateText: true), kind: "status", row: pending.id) }
        let outcome: CommandLogEntry.Outcome
        switch status {
        case .done: outcome = .done
        case .stopped: outcome = .stopped
        case .failed(let line): outcome = .failed(line)
        default: outcome = .ignored("")
        }
        recordCommand(CommandLogEntry(date: began, phrase: pending.transcript, resolver: .localModel, steps: [],
                                      outcome: outcome, durationMs: CommandLogEntry.milliseconds(clock.duration(to: .now))), source: pending.source)
        var trace = pending.trace
        trace.actionsDone = .now
        PipelineLog.utterance(trace: trace, transcript: pending.transcript, outcome: "router(\(kind))", detail: "router(\(kind))")
        publishStatus()
    }

    /// Why an unmatched utterance ran nothing: the LLM-off hint once, then "didn't catch that".
    private func noResolverHint() -> String {
        if llmOffShown { return PipelineText.didntCatch }
        llmOffShown = true
        return config.intentBackend == .off ? PipelineText.llmDisabled : PipelineText.llmOff
    }

    /// Outcome kind for the log; `detailed` adds the model's text (private log field only).
    private static func kind(_ outcome: TaskOutcome, detailed: Bool = false) -> String {
        switch outcome {
        case .done(let s): detailed ? "done: \(s)" : "done"
        case .stuck(let s): detailed ? "stuck: \(s)" : "stuck"
        case .ignored: "ignored"
        case .stopped: "stopped"
        case .failed(let s): detailed ? "failed: \(s)" : "failed"
        }
    }
}
