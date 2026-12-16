import Foundation

/// `auto`: the local model first, Claude only for what it cannot do (plan L6). `claudeFirst`: what `auto` meant before
/// L6, Claude for every request when a key is set, else the local model.
public enum IntentBackend: String, Codable, Sendable, CaseIterable { case auto, claudeFirst, claude, local, off }
public enum EffectiveBackend: Equatable, Sendable { case claude, local, off }
/// Where the Anthropic key in effect came from; only for the menu line, never the key itself.
public enum KeySource: Sendable, Equatable { case file, environment }
public enum DesktopHarnessChoice: String, Codable, Sendable, CaseIterable { case auto, agentDesktop, native }

public struct AppConfig: Codable, Equatable, Sendable {
    public var anthropicAPIKey: String?
    /// Set only by `load`; not part of the file format.
    public private(set) var anthropicKeySource: KeySource?
    public var intentModel: String = "claude-haiku-5-5"
    /// Claude `output_config.effort`: low | medium | high | xhigh | max.
    public var intentEffort: String = "low"
    /// The Claude agent harness (plan A3, decision D6): its model, effort, fast mode, steps and token cap per task.
    /// Read through `agentSettings`; `load` checks them and keeps one line per value it did not take (`agentNotes`).
    /// The classic conversation loop does not read them.
    public var agentModel: String = AgentSettings.defaultModel
    public var agentEffort: String = AgentSettings.defaultEffort
    public var agentFastMode: Bool = false
    public var maxAgentSteps: Int = AgentSettings.defaultMaxSteps
    public var agentTaskTokenCap: Int = AgentSettings.defaultTaskTokenCap
    /// The agent harness offers Claude's computer-use toolset (plan V6). Off for a comparison run without it.
    public var agentPixelTools: Bool = true
    /// Set only by `load`: a line for each agent value that fell back. Not part of the file format.
    public private(set) var agentNotes: [String] = []
    /// Today's Claude spend cap in dollars (plan H2); nil is off. `load` turns 0, a negative or a non-number off.
    public var claudeDailyCapUSD: Double?
    /// Set by the app while today's spend is at `claudeDailyCapUSD` (not part of the file format): `auto` then runs
    /// on the local model until midnight.
    public var claudeCapped = false
    public var asrModelVersion: String = "v2"
    /// Trailing silence (ms) before the VAD ends an utterance. 1000 ms lets the user pause mid-command.
    public var silenceMs: Int = 1000
    /// Trailing silence (ms) after which a phrase that is already a complete grammar command or a stop phrase is acted
    /// on without waiting for `silenceMs`. 0 turns it off. A chunk count underneath (256 ms each), like `silenceMs`.
    public var earlySilenceMs: Int = 350
    /// After an utterance is transcribed, wait this long (ms) for speech to resume before acting; if it
    /// resumes, the two pieces are merged into one request. Grammar commands (e.g. "go back") skip the wait.
    public var mergeWindowMs: Int = 500
    /// Same, when the transcript sounds unfinished ("click the", "open").
    public var mergeWindowUnfinishedMs: Int = 1500
    /// Same, for a complete command that ends on a command word ("click", "hide", "find"). At most
    /// `mergeWindowUnfinishedMs`. The app reads it once the pipeline passes it to `UtteranceMerger`; until then the
    /// merger's own default (also 600) applies.
    public var mergeWindowCompleteMs: Int = 600
    public var gridColumns: Int = 10
    public var gridRows: Int = 8
    public var moveStepPx: Int = 50
    public var scrollStepLines: Int = 5
    /// How long the pointer takes to glide to a click or move target, in ms; 0 jumps.
    public var pointerGlideMs: Int = 100
    /// Size of the numbers on label badges, in points; the grid's numbers scale with it (plan U3). 9 to 24.
    public var labelSize: Int = 12
    /// Opacity of the label badges and the grid, in percent (plan U3). 30 to 100.
    public var overlayOpacity: Int = 100
    /// Whether the user's own key press, click, scroll or pointer move stops a running task.
    public var stopOnUserInput: Bool = true
    /// Click a named or numbered control with its accessibility press when it has one, so the pointer does not move;
    /// false clicks with the pointer whenever the control is in plain view (NH-387).
    public var pressFirst: Bool = true
    /// How long (seconds) a conversation-loop task the user took over waits, paused, for "continue" (NH-227). 0 ends it
    /// at once, as before.
    public var takeoverPauseSeconds: Int = 60
    /// Read the screen and warm the model while a task request is still being spoken (NH-227).
    public var earlyStart: Bool = true
    /// Start the local router's call at the first pause or the end-of-turn signal, on the words so far; only reads run
    /// before the end of speech is confirmed (plan P1).
    public var speculativeStart: Bool = true
    public var intentBackend: IntentBackend = .auto
    public var localModel: String?
    public var ollamaURL: String = AppConfig.defaultOllamaURL
    /// The API the server at `ollamaURL` speaks: Ollama's own, or an OpenAI-compatible one (NH-389).
    public var localAPI: LocalAPI = .ollama
    /// Task loop: maximum observe→act steps per task.
    public var maxTaskSteps: Int = 12
    /// Task loop: the step cap for a goal about playing media (a stream site throws overlays and pop-unders first).
    public var maxMediaTaskSteps: Int = 24
    /// Task loop: per-step model deadline (ms).
    public var llmDeadlineMs: Int = 12000
    /// Task loop: how long (ms) to wait for the screen to settle after acting.
    public var settleMs: Int = 3000
    /// Task loop: how long (ms) the app's Accessibility notifications must stay quiet before the screen is read after
    /// acting (bounded by `settleMs`). 0 turns notification settling off: every step polls.
    public var settleQuietMs: Int = 150
    /// Task loop: maximum screen elements sent to the model.
    public var maxObservedElements: Int = 120
    /// Local backend overrides. A 7B model on an M1 Pro prefills 140-670 tokens/s and decodes ~14 tokens/s, so a
    /// step costs 5-20 s; `llmDeadlineMs` is tuned for Claude over the network. Each element adds ~14 prompt tokens.
    public var localLlmDeadlineMs: Int = 30000
    public var localMaxObservedElements: Int = 40
    /// Desktop harness for the task loop: `auto` uses agent-desktop when its binary is found and Accessibility is
    /// granted, else the native AX/CGEvent path.
    public var desktopHarness: DesktopHarnessChoice = .auto
    /// Absolute path of the agent-desktop binary; nil searches the usual install locations.
    public var agentDesktopPath: String?
    /// Per-command deadline (ms) for agent-desktop actions.
    public var agentDesktopTimeoutMs: Int = 8000
    /// `--timeout-ms` for snapshots (ms); fixed, never derived from the settle budget.
    public var agentDesktopSnapshotMs: Int = 3000
    /// Retry a harness action once with `--headed` when nothing was delivered.
    public var agentDesktopHeadedFallback: Bool = true
    /// Start an agent-desktop session (with its trace) per task.
    public var agentDesktopTrace: Bool = false
    /// Turn on the system's voice processing (echo cancellation) on the microphone, so audio the Mac's own
    /// speakers play is removed before VAD and ASR. Capture goes on without it if macOS refuses.
    public var echoCancellation: Bool = true
    /// Decode the words while the user speaks: the HUD shows them, a stop phrase halts a running task at once, and an
    /// easy-to-undo command acts after `shortPauseMs`. False turns those three off; the waits by command stay.
    public var partialTranscripts: Bool = true
    /// The pause (ms) after which a complete, easy-to-undo command (scroll, move the pointer, show numbers, switch mode)
    /// acts. 0 turns it off. Measured in 16 ms steps from the audio level; ignored when `partialTranscripts` is false.
    public var shortPauseMs: Int = 200
    /// Let FluidAudio's end-of-utterance model (Parakeet EOU 120M, downloaded on first use) close a complete command or
    /// a task request at the short pause or the early close when it hears the speaker finish (NH-228). Never a
    /// destructive command, never in dictation. Ignored when `partialTranscripts` is false; if the model can't load,
    /// the waits are as without it.
    public var endOfTurnModel: Bool = true
    /// Speaker verification (NH-220), used only once a voice is enrolled: the score against the voice print (cosine,
    /// 0 to 1) an utterance needs to act. `speakerShortThreshold` is the lower bar for under a second of speech, where
    /// scores are lower; `speakerConfidentThreshold` the bar for commands that close, delete, send, lock or ask first.
    /// `load` keeps short ≤ threshold ≤ confident.
    public var speakerThreshold: Double = 0.55
    public var speakerShortThreshold: Double = 0.5
    public var speakerConfidentThreshold: Double = 0.57
    /// What NoHands says out loud: `off`, `outcomes` (a task's finish line) or `all` (also questions and readings).
    /// Unlike the other keys it takes effect without a restart when the menu or a voice phrase changes it.
    public var speakFeedback: SpeakLevel = .off
    /// Speak an answer the answer panel shows (plan C6), and every question NoHands waits on (plan P5), whatever
    /// `speakFeedback` says. A long answer or question is never read out (`AnswerSpeech`, `QuestionSpeech`); the
    /// user's speech cuts it off.
    public var speakAnswers: Bool = false
    /// Read the draft card's message aloud before its countdown (plan P5); the countdown starts when the reading ends.
    /// Its own key, off by default: a private message read aloud is heard by anyone in the room.
    public var readDrafts: Bool = false
    /// Optional attention word (up to three words). When set, command mode acts only on utterances that start
    /// with it; everything else is ignored silently. Empty means off. `load` stores it normalized, or empty when
    /// it cannot be used (more than three words, or a stop phrase).
    public var attentionWord: String = ""
    /// Task loop, Claude backend only: send a picture of the focused window on steps where the accessibility tree
    /// failed (see `visionEnabled`). Off by default; needs the Screen Recording permission.
    public var visionFallback: Bool = false
    /// How long (ms) after a task ends that "no, the other one" and similar requests refer back to it. 0 turns it off.
    public var followUpWindowMs: Int = 30000
    /// Remember the steps of tasks that ended `done` and hint them to the model when a similar goal comes in (NH-46).
    /// Off, nothing is matched or saved and an existing routes file is left as it is.
    public var routeMemory: Bool = true
    /// Remember the last few commands and the tabs they opened, in memory only (NH-235): model requests are told what
    /// was just done, and "that tab" and "the new tab" find the tab that opened last. Off, nothing is kept or sent.
    public var recentMemory: Bool = true
    /// Install a registry pack, with no question, when an app with no pack comes to the front (NH-244). `false`: packs
    /// are only fetched from Packs > Browse… and the CLI, after a yes.
    public var autoPacks: Bool = true
    /// Send each pack NoHands makes with the local model to the registry repo as a pull request, through `gh` (NH-246).
    /// Off by default: the pull request is public and shows the user's GitHub login and the app.
    public var submitPacks: Bool = false
    /// Replay a saved route that matches the goal without asking the model, checking each step (NH-213). Off, routes are
    /// still saved and hinted. Needs `routeMemory`.
    public var routeReplay: Bool = true
    /// When the model says `done` in the same step as actions, run them, read the screen again and ask once more
    /// before the task ends (NH-194). Off, such a `done` ends the task at once and saves no route.
    public var confirmDone: Bool = true
    /// Which task loop runs (NH-206): `auto` runs the conversation loop on the Claude backend and the classic loop on
    /// the local one; `conversation` and `classic` pick one (the local backend always gets the classic loop).
    public var taskLoop: TaskLoop = .auto
    /// Which harness the Claude conversation loop uses (plan A1): `classic` sends today's prompt and tools exactly;
    /// `agent` sends `AgentPrompt` (and, from A2, the typed tools). Classic stays the default until M1 runs with a key.
    public var agentHarness: AgentHarness = .classic
    /// What the local backend does with a request the grammar does not match (L2): `router` asks the model once to pick
    /// a skill, a near command or a refusal; `experimental` runs the classic task loop instead.
    public var localTasks: LocalTasks = .router
    /// Short tasks (L8): when the local router finds no skill, the local model may choose one of the front app's menu
    /// items or named controls, up to three checked steps. Off, such a request is only "not supported".
    public var shortTasks: Bool = true
    /// While Claude runs a task, what skills read from private context (threads, mail, contacts, calendar, clipboard)
    /// and memory stay on the Mac, and writing and answers from them run on the local model (plan L6, decision D5).
    public var privateCompose: Bool = false
    /// The user's standing instruction for how NoHands writes for them (NH-401), added to the writer, draft-edit and
    /// rewrite prompts only (`WritingPreference`). Trimmed and cut to `WritingPreference.maxCharacters`; nil is none.
    public var writingInstructions: String?
    /// Bundle IDs of apps (a call app) in which NoHands goes to sleep by itself, and wakes when they leave the front
    /// (NH-403, `AppSleepRule`). Empty is off.
    public var sleepInApps: [String] = []
    /// The conversation loop sends a downscaled picture of the focused window with each step's screen (NH-206).
    public var taskScreenshots: Bool = true
    /// Record each command in the command log (NH-156). Off, nothing new is recorded; existing entries stay until cleared.
    public var commandLog: Bool = true
    /// Keep each correction (heard, then meant) in `~/.config/nohands/corrections.json` (NH-267). Off unless set.
    public var correctionLog: Bool = false
    /// `messages.read_thread` reads a thread given by address from `~/Library/Messages/chat.db`, read-only, instead of
    /// the open window (plan C1, decision D2). Needs Full Disk Access. Off unless set.
    public var messagesDatabase: Bool = false
    /// The pack registry URL (NH-85): nil is the default registry (NH-243), `""` turns the registry off. Read through `packRegistry`.
    public var packRegistryURL: String?
    /// Base64 of the registry's 32-byte Ed25519 public key; required for any URL other than the default.
    public var packRegistryKey: String?
    /// Score a short command's audio against the known phrases and on-screen names, and act on one the audio supports
    /// about as well as the words heard (NH-219). Command mode only; needs a ~100 MB model downloaded on first use.
    public var acousticScoring: Bool = false
    /// How far ahead of the heard words a phrase must score (per 80 ms frame); negative lets it trail a little.
    public var acousticMargin: Double = 0
    /// How far ahead of the best phrase that does something else it must score (per frame).
    public var acousticRunnerUpMargin: Double = 0.2
    /// How freely skills run, by consequence class (plan C5); read through `skillPolicy`. `load` keeps `pays` and
    /// `deletes` at `ask` and an unknown class or value at its safe default.
    public var skillAutonomy = SkillAutonomySetting()
    /// How long a skill's countdown (a draft card, D1) runs before it goes ahead, in ms.
    public var skillCountdownMs: Int = 4000
    /// The registered hotkey that opens the command bar (plan U1), as written ("control+option+command+space"); nil is
    /// the default, "off" registers none. Read through `commandBarShortcut`.
    public var commandBarHotkey: String?
    /// The user's own words: misheard spellings swapped for the right ones in every transcript (see `Vocabulary`).
    public private(set) var vocabulary = Vocabulary()
    /// The user's named step sequences, run by saying the name (see `Macros`).
    public private(set) var macros = Macros()

    public static let defaultOllamaURL = "http://127.0.0.1:11434"
    public static let efforts = ["low", "medium", "high", "xhigh", "max"]

    public init() {}

    /// The speaker check's bars from the three `speaker…Threshold` keys.
    public var speakerThresholds: SpeakerThresholds {
        SpeakerThresholds(accept: Float(speakerThreshold), short: Float(speakerShortThreshold),
                          confident: Float(speakerConfidentThreshold))
    }

    private enum CodingKeys: String, CodingKey {
        case anthropicAPIKey, intentModel, intentEffort, claudeDailyCapUSD, agentModel, agentEffort, agentFastMode, maxAgentSteps, agentTaskTokenCap, agentPixelTools, asrModelVersion, silenceMs, earlySilenceMs, mergeWindowMs, mergeWindowUnfinishedMs, mergeWindowCompleteMs
        case gridColumns, gridRows, moveStepPx, scrollStepLines, pointerGlideMs, labelSize, overlayOpacity, stopOnUserInput, pressFirst, takeoverPauseSeconds, earlyStart, speculativeStart
        case intentBackend, localModel, ollamaURL, localAPI
        case maxTaskSteps, maxMediaTaskSteps, llmDeadlineMs, settleMs, settleQuietMs, maxObservedElements
        case localLlmDeadlineMs, localMaxObservedElements
        case desktopHarness, agentDesktopPath, agentDesktopTimeoutMs, agentDesktopSnapshotMs, agentDesktopHeadedFallback, agentDesktopTrace
        case echoCancellation, speakFeedback, speakAnswers, readDrafts, attentionWord, visionFallback, vocabulary, macros, followUpWindowMs, routeMemory, routeReplay, commandLog, correctionLog, messagesDatabase, recentMemory, autoPacks, submitPacks
        case confirmDone, taskLoop, agentHarness, taskScreenshots, localTasks, shortTasks, privateCompose, writingInstructions, sleepInApps
        case packRegistryURL, packRegistryKey
        case partialTranscripts, shortPauseMs, endOfTurnModel
        case speakerThreshold, speakerShortThreshold, speakerConfidentThreshold
        case acousticScoring, acousticMargin, acousticRunnerUpMargin
        case skillAutonomy, skillCountdownMs, commandBarHotkey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var d = AppConfig()
        d.anthropicAPIKey = try c.decodeIfPresent(String.self, forKey: .anthropicAPIKey)
        d.intentModel = try c.decodeIfPresent(String.self, forKey: .intentModel) ?? d.intentModel
        // Lenient: a value that is not a number is off.
        d.claudeDailyCapUSD = (try? c.decodeIfPresent(Double.self, forKey: .claudeDailyCapUSD)) ?? nil
        // Lenient: a value of the wrong type keeps the default.
        d.agentModel = (try? c.decodeIfPresent(String.self, forKey: .agentModel)) ?? d.agentModel
        d.agentEffort = (try? c.decodeIfPresent(String.self, forKey: .agentEffort)) ?? d.agentEffort
        d.agentFastMode = (try? c.decodeIfPresent(Bool.self, forKey: .agentFastMode)) ?? d.agentFastMode
        d.maxAgentSteps = (try? c.decodeIfPresent(Int.self, forKey: .maxAgentSteps)) ?? d.maxAgentSteps
        d.agentTaskTokenCap = (try? c.decodeIfPresent(Int.self, forKey: .agentTaskTokenCap)) ?? d.agentTaskTokenCap
        d.agentPixelTools = (try? c.decodeIfPresent(Bool.self, forKey: .agentPixelTools)) ?? d.agentPixelTools
        d.asrModelVersion = try c.decodeIfPresent(String.self, forKey: .asrModelVersion) ?? d.asrModelVersion
        d.intentEffort = try c.decodeIfPresent(String.self, forKey: .intentEffort) ?? d.intentEffort
        d.silenceMs = try c.decodeIfPresent(Int.self, forKey: .silenceMs) ?? d.silenceMs
        d.earlySilenceMs = try c.decodeIfPresent(Int.self, forKey: .earlySilenceMs) ?? d.earlySilenceMs
        d.mergeWindowMs = try c.decodeIfPresent(Int.self, forKey: .mergeWindowMs) ?? d.mergeWindowMs
        d.mergeWindowUnfinishedMs = try c.decodeIfPresent(Int.self, forKey: .mergeWindowUnfinishedMs) ?? d.mergeWindowUnfinishedMs
        d.mergeWindowCompleteMs = try c.decodeIfPresent(Int.self, forKey: .mergeWindowCompleteMs) ?? d.mergeWindowCompleteMs
        d.gridColumns = try c.decodeIfPresent(Int.self, forKey: .gridColumns) ?? d.gridColumns
        d.gridRows = try c.decodeIfPresent(Int.self, forKey: .gridRows) ?? d.gridRows
        d.moveStepPx = try c.decodeIfPresent(Int.self, forKey: .moveStepPx) ?? d.moveStepPx
        d.scrollStepLines = try c.decodeIfPresent(Int.self, forKey: .scrollStepLines) ?? d.scrollStepLines
        d.pointerGlideMs = try c.decodeIfPresent(Int.self, forKey: .pointerGlideMs) ?? d.pointerGlideMs
        // A wrong type keeps the default rather than failing the whole file: a voice phrase writes these.
        d.labelSize = (try? c.decodeIfPresent(Int.self, forKey: .labelSize)) ?? d.labelSize
        d.overlayOpacity = (try? c.decodeIfPresent(Int.self, forKey: .overlayOpacity)) ?? d.overlayOpacity
        // Lenient: a value that is not a bool keeps the default.
        d.stopOnUserInput = (try? c.decodeIfPresent(Bool.self, forKey: .stopOnUserInput)) ?? d.stopOnUserInput
        d.pressFirst = (try? c.decodeIfPresent(Bool.self, forKey: .pressFirst)) ?? d.pressFirst
        d.takeoverPauseSeconds = (try? c.decodeIfPresent(Int.self, forKey: .takeoverPauseSeconds)) ?? d.takeoverPauseSeconds
        d.earlyStart = (try? c.decodeIfPresent(Bool.self, forKey: .earlyStart)) ?? d.earlyStart
        d.speculativeStart = (try? c.decodeIfPresent(Bool.self, forKey: .speculativeStart)) ?? d.speculativeStart
        // Unknown backend values fall back to .auto instead of invalidating the config.
        d.intentBackend = (try c.decodeIfPresent(String.self, forKey: .intentBackend)).flatMap(IntentBackend.init(rawValue:)) ?? .auto
        d.localModel = try c.decodeIfPresent(String.self, forKey: .localModel)
        d.ollamaURL = try c.decodeIfPresent(String.self, forKey: .ollamaURL) ?? d.ollamaURL
        // Lenient: a missing key, an unknown string or a non-string is `ollama`.
        d.localAPI = ((try? c.decodeIfPresent(String.self, forKey: .localAPI)) ?? nil).flatMap(LocalAPI.init(rawValue:)) ?? .ollama
        d.maxTaskSteps = try c.decodeIfPresent(Int.self, forKey: .maxTaskSteps) ?? d.maxTaskSteps
        d.maxMediaTaskSteps = try c.decodeIfPresent(Int.self, forKey: .maxMediaTaskSteps) ?? d.maxMediaTaskSteps
        d.llmDeadlineMs = try c.decodeIfPresent(Int.self, forKey: .llmDeadlineMs) ?? d.llmDeadlineMs
        d.settleMs = try c.decodeIfPresent(Int.self, forKey: .settleMs) ?? d.settleMs
        d.settleQuietMs = try c.decodeIfPresent(Int.self, forKey: .settleQuietMs) ?? d.settleQuietMs
        d.maxObservedElements = try c.decodeIfPresent(Int.self, forKey: .maxObservedElements) ?? d.maxObservedElements
        d.localLlmDeadlineMs = try c.decodeIfPresent(Int.self, forKey: .localLlmDeadlineMs) ?? d.localLlmDeadlineMs
        d.localMaxObservedElements = try c.decodeIfPresent(Int.self, forKey: .localMaxObservedElements) ?? d.localMaxObservedElements
        d.desktopHarness = (try c.decodeIfPresent(String.self, forKey: .desktopHarness)).flatMap(DesktopHarnessChoice.init(rawValue:)) ?? .auto
        d.agentDesktopPath = try c.decodeIfPresent(String.self, forKey: .agentDesktopPath)
        d.agentDesktopTimeoutMs = try c.decodeIfPresent(Int.self, forKey: .agentDesktopTimeoutMs) ?? d.agentDesktopTimeoutMs
        d.agentDesktopSnapshotMs = try c.decodeIfPresent(Int.self, forKey: .agentDesktopSnapshotMs) ?? d.agentDesktopSnapshotMs
        d.agentDesktopHeadedFallback = try c.decodeIfPresent(Bool.self, forKey: .agentDesktopHeadedFallback) ?? d.agentDesktopHeadedFallback
        d.agentDesktopTrace = try c.decodeIfPresent(Bool.self, forKey: .agentDesktopTrace) ?? d.agentDesktopTrace
        d.echoCancellation = try c.decodeIfPresent(Bool.self, forKey: .echoCancellation) ?? d.echoCancellation
        // Lenient: a missing key, an unknown string or a non-string is `off`.
        d.speakFeedback = ((try? c.decodeIfPresent(String.self, forKey: .speakFeedback)) ?? nil).flatMap(SpeakLevel.init(rawValue:)) ?? .off
        d.attentionWord = try c.decodeIfPresent(String.self, forKey: .attentionWord) ?? d.attentionWord
        d.visionFallback = try c.decodeIfPresent(Bool.self, forKey: .visionFallback) ?? d.visionFallback
        d.followUpWindowMs = try c.decodeIfPresent(Int.self, forKey: .followUpWindowMs) ?? d.followUpWindowMs
        d.packRegistryURL = try c.decodeIfPresent(String.self, forKey: .packRegistryURL)
        d.packRegistryKey = try c.decodeIfPresent(String.self, forKey: .packRegistryKey)
        // Lenient: a value that is not a bool keeps the default.
        d.routeMemory = (try? c.decodeIfPresent(Bool.self, forKey: .routeMemory)) ?? d.routeMemory
        d.routeReplay = (try? c.decodeIfPresent(Bool.self, forKey: .routeReplay)) ?? d.routeReplay
        d.recentMemory = (try? c.decodeIfPresent(Bool.self, forKey: .recentMemory)) ?? d.recentMemory
        d.autoPacks = (try? c.decodeIfPresent(Bool.self, forKey: .autoPacks)) ?? d.autoPacks
        d.submitPacks = (try? c.decodeIfPresent(Bool.self, forKey: .submitPacks)) ?? d.submitPacks
        d.commandLog = (try? c.decodeIfPresent(Bool.self, forKey: .commandLog)) ?? d.commandLog
        d.correctionLog = (try? c.decodeIfPresent(Bool.self, forKey: .correctionLog)) ?? d.correctionLog
        d.messagesDatabase = (try? c.decodeIfPresent(Bool.self, forKey: .messagesDatabase)) ?? d.messagesDatabase
        d.speakAnswers = (try? c.decodeIfPresent(Bool.self, forKey: .speakAnswers)) ?? d.speakAnswers
        d.readDrafts = (try? c.decodeIfPresent(Bool.self, forKey: .readDrafts)) ?? d.readDrafts
        d.confirmDone = (try? c.decodeIfPresent(Bool.self, forKey: .confirmDone)) ?? d.confirmDone
        d.partialTranscripts = (try? c.decodeIfPresent(Bool.self, forKey: .partialTranscripts)) ?? d.partialTranscripts
        d.shortPauseMs = (try? c.decodeIfPresent(Int.self, forKey: .shortPauseMs)) ?? d.shortPauseMs
        d.endOfTurnModel = (try? c.decodeIfPresent(Bool.self, forKey: .endOfTurnModel)) ?? d.endOfTurnModel
        d.speakerThreshold = (try? c.decodeIfPresent(Double.self, forKey: .speakerThreshold)) ?? d.speakerThreshold
        d.speakerShortThreshold = (try? c.decodeIfPresent(Double.self, forKey: .speakerShortThreshold)) ?? d.speakerShortThreshold
        d.speakerConfidentThreshold = (try? c.decodeIfPresent(Double.self, forKey: .speakerConfidentThreshold)) ?? d.speakerConfidentThreshold
        d.taskScreenshots = (try? c.decodeIfPresent(Bool.self, forKey: .taskScreenshots)) ?? d.taskScreenshots
        // Lenient: a value of the wrong type keeps the default.
        d.acousticScoring = (try? c.decodeIfPresent(Bool.self, forKey: .acousticScoring)) ?? d.acousticScoring
        d.acousticMargin = (try? c.decodeIfPresent(Double.self, forKey: .acousticMargin)) ?? d.acousticMargin
        d.acousticRunnerUpMargin = (try? c.decodeIfPresent(Double.self, forKey: .acousticRunnerUpMargin)) ?? d.acousticRunnerUpMargin
        // Lenient: anything but an object is the safe default; each bad entry keeps its class's default.
        d.skillAutonomy = (try? c.decodeIfPresent(SkillAutonomySetting.self, forKey: .skillAutonomy)) ?? d.skillAutonomy
        d.skillCountdownMs = (try? c.decodeIfPresent(Int.self, forKey: .skillCountdownMs)) ?? d.skillCountdownMs
        // Lenient: a non-string is a value that is not a shortcut, so it falls back with a line rather than vanishing.
        if c.contains(.commandBarHotkey), (try? c.decodeNil(forKey: .commandBarHotkey)) != true {
            d.commandBarHotkey = (try? c.decode(String.self, forKey: .commandBarHotkey)) ?? "?"
        }
        // Lenient: a missing key, an unknown string or a non-string is `auto`.
        d.taskLoop = ((try? c.decodeIfPresent(String.self, forKey: .taskLoop)) ?? nil).flatMap(TaskLoop.init(rawValue:)) ?? .auto
        // Lenient: a missing key, an unknown string or a non-string is `classic`.
        d.agentHarness = ((try? c.decodeIfPresent(String.self, forKey: .agentHarness)) ?? nil).flatMap(AgentHarness.init(rawValue:)) ?? .classic
        // Lenient: a missing key, an unknown string or a non-string is `router`.
        d.localTasks = ((try? c.decodeIfPresent(String.self, forKey: .localTasks)) ?? nil).flatMap(LocalTasks.init(rawValue:)) ?? .router
        d.shortTasks = ((try? c.decodeIfPresent(Bool.self, forKey: .shortTasks)) ?? nil) ?? true
        d.privateCompose = ((try? c.decodeIfPresent(Bool.self, forKey: .privateCompose)) ?? nil) ?? false
        // Lenient: a non-string or an empty string is none.
        d.writingInstructions = WritingPreference.normalized((try? c.decodeIfPresent(String.self, forKey: .writingInstructions)) ?? nil)
        // Lenient: a value that is not a list is empty; an entry that is not a string is skipped.
        d.sleepInApps = AppSleepRule.apps(from: (try? c.decodeIfPresent([AppSleepRule.Entry].self, forKey: .sleepInApps)) ?? nil)
        // Lenient: a `vocabulary` that is not a list is ignored and counted as one skipped entry; each bad entry is skipped inside `Vocabulary`.
        if c.contains(.vocabulary) {
            d.vocabulary = (try? c.decode(Vocabulary.self, forKey: .vocabulary)) ?? Vocabulary(skipped: 1)
        }
        // Same for `macros`: anything but an object counts as one skipped macro.
        if c.contains(.macros) {
            d.macros = (try? c.decode(Macros.self, forKey: .macros)) ?? Macros(skipped: 1)
        }
        self = d
    }

    /// Decodes `data` (missing keys → defaults, unknown keys ignored, numeric values clamped);
    /// then `environment["ANTHROPIC_API_KEY"]` overrides the key. Invalid JSON throws.
    public static func load(from data: Data?, environment: [String: String]) throws -> AppConfig {
        var config = AppConfig()
        if let data {
            config = try JSONDecoder().decode(AppConfig.self, from: data)
        }
        config.gridColumns = min(max(config.gridColumns, 1), 40)
        config.gridRows = min(max(config.gridRows, 1), 40)
        config.moveStepPx = min(max(config.moveStepPx, 1), 2000)
        config.scrollStepLines = min(max(config.scrollStepLines, 1), 50)
        config.pointerGlideMs = min(max(config.pointerGlideMs, 0), 300)
        config.labelSize = min(max(config.labelSize, Look.labelSizes.lowerBound), Look.labelSizes.upperBound)
        config.overlayOpacity = min(max(config.overlayOpacity, Look.opacities.lowerBound), Look.opacities.upperBound)
        config.takeoverPauseSeconds = min(max(config.takeoverPauseSeconds, 0), 600)
        config.silenceMs = min(max(config.silenceMs, 100), 3000)
        config.earlySilenceMs = min(max(config.earlySilenceMs, 0), 3000)
        config.mergeWindowMs = min(max(config.mergeWindowMs, 0), 5000)
        config.mergeWindowUnfinishedMs = min(max(config.mergeWindowUnfinishedMs, config.mergeWindowMs), 5000)
        config.mergeWindowCompleteMs = min(max(config.mergeWindowCompleteMs, 0), config.mergeWindowUnfinishedMs)
        config.maxTaskSteps = min(max(config.maxTaskSteps, 1), 30)
        config.maxMediaTaskSteps = min(max(config.maxMediaTaskSteps, 1), 30)
        config.llmDeadlineMs = min(max(config.llmDeadlineMs, 2000), 60000)
        config.settleMs = min(max(config.settleMs, 0), 10000)
        config.settleQuietMs = min(max(config.settleQuietMs, 0), 2000)
        config.maxObservedElements = min(max(config.maxObservedElements, 10), 300)
        config.localLlmDeadlineMs = min(max(config.localLlmDeadlineMs, 2000), 120000)
        config.localMaxObservedElements = min(max(config.localMaxObservedElements, 10), 300)
        config.followUpWindowMs = min(max(config.followUpWindowMs, 0), 120000)
        config.agentDesktopTimeoutMs = min(max(config.agentDesktopTimeoutMs, 1000), 60000)
        config.agentDesktopSnapshotMs = min(max(config.agentDesktopSnapshotMs, 500), 10000)
        config.shortPauseMs = min(max(config.shortPauseMs, 0), 1000)
        config.speakerThreshold = min(max(config.speakerThreshold, 0), 1)
        config.speakerShortThreshold = min(max(config.speakerShortThreshold, 0), config.speakerThreshold)
        config.speakerConfidentThreshold = min(max(config.speakerConfidentThreshold, config.speakerThreshold), 1)
        config.acousticMargin = config.acousticMargin.isFinite ? min(max(config.acousticMargin, -2), 2) : AppConfig().acousticMargin
        config.acousticRunnerUpMargin = config.acousticRunnerUpMargin.isFinite
            ? min(max(config.acousticRunnerUpMargin, 0), 2) : AppConfig().acousticRunnerUpMargin
        config.skillCountdownMs = min(max(config.skillCountdownMs, 2000), 15000)
        config.anthropicKeySource = (config.anthropicAPIKey ?? "").isEmpty ? nil : .file
        config.attentionWord = AttentionGate(configured: config.attentionWord).words.joined(separator: " ")
        if !AppConfig.efforts.contains(config.intentEffort) { config.intentEffort = AppConfig().intentEffort }
        let agent = AgentSettings.resolve(model: config.agentModel, effort: config.agentEffort, fastMode: config.agentFastMode,
                                          maxSteps: config.maxAgentSteps, taskTokenCap: config.agentTaskTokenCap)
        config.agentModel = agent.settings.model
        config.agentEffort = agent.settings.effort
        config.agentFastMode = agent.settings.fastMode
        config.maxAgentSteps = agent.settings.maxSteps
        config.agentTaskTokenCap = agent.settings.taskTokenCap
        config.agentNotes = agent.notes
        if let cap = config.claudeDailyCapUSD, !(cap.isFinite && cap > 0) { config.claudeDailyCapUSD = nil }
        if let key = environment["ANTHROPIC_API_KEY"], !key.isEmpty {
            config.anthropicAPIKey = key
            config.anthropicKeySource = .environment
        }
        return config
    }

    public var grammarConfig: GrammarConfig {
        var g = GrammarConfig()
        g.moveStepPx = moveStepPx
        g.scrollStepLines = scrollStepLines
        return g
    }

    /// The configured pack registry: none set, off, a checked https URL, or why the URL was refused.
    public var packRegistry: PackRegistry.Setting { PackRegistry.setting(urlString: packRegistryURL) }

    /// The keys that may vouch for the configured registry: the built-in keys for the default, the user's key for a
    /// custom URL (none when it is missing or malformed), and none when the registry is off or refused.
    public var packRegistryTrustedKeys: [PackRegistry.TrustedKey] {
        switch packRegistry {
        case .url(let url): return PackRegistry.trustedKeys(url: url, customKey: packRegistryKey)
        case .none, .off, .invalid: return []
        }
    }

    /// The command bar's hotkey: on, off, or the default with the one line that says why the value was not taken.
    public var commandBarShortcut: Hotkey.Setting { Hotkey.setting(commandBarHotkey) }

    /// The policy `SkillGuard` reads, from `skillAutonomy` and `skillCountdownMs`.
    public var skillPolicy: SkillPolicy {
        SkillPolicy(byClass: skillAutonomy.byClass, countdown: .milliseconds(skillCountdownMs))
    }

    /// The agent harness's checked model and budget (plan A3).
    public var agentSettings: AgentSettings {
        AgentSettings(model: agentModel, effort: agentEffort, fastMode: agentFastMode, maxSteps: maxAgentSteps,
                      taskTokenCap: agentTaskTokenCap, pixelTools: agentPixelTools)
    }

    public var attentionGate: AttentionGate { AttentionGate(configured: attentionWord) }

    public var acousticMargins: AcousticMargins { AcousticMargins(transcript: acousticMargin, runnerUp: acousticRunnerUpMargin) }

    /// The backend a request the grammar did not match goes to first. `auto` is always the local model: Claude gets
    /// only what it cannot do, through `ClaudeHandoff`.
    public var effectiveBackend: EffectiveBackend {
        let hasKey = !(anthropicAPIKey ?? "").isEmpty
        switch intentBackend {
        case .auto: return .local
        case .claudeFirst: return hasKey && !claudeCapped ? .claude : .local
        case .claude: return hasKey ? .claude : .off
        case .local: return .local
        case .off: return .off
        }
    }

    /// Pictures are sent only with the flag on and Claude as the backend; the local model never gets one.
    public var visionEnabled: Bool { visionFallback && effectiveBackend == .claude }

    /// The conversation loop's pictures: the key on, Claude as the backend, and a loop setting that can pick it.
    public var conversationScreenshotsEnabled: Bool { taskScreenshots && effectiveBackend == .claude && taskLoop != .classic }

    /// Element cap for the backend in use (each resolver reads its own deadline key).
    public var observedElementCap: Int { effectiveBackend == .local ? localMaxObservedElements : maxObservedElements }

    /// The configured Ollama URL if it is plain `http` to a loopback host; otherwise the default.
    public var ollamaBaseURL: URL {
        let fallback = URL(string: AppConfig.defaultOllamaURL)!
        guard let url = URL(string: ollamaURL), url.scheme == "http",
              let host = url.host?.lowercased(),
              ["127.0.0.1", "localhost", "::1"].contains(host) else { return fallback }
        return url
    }

    /// Per RAM tier, from the L1 bake-off (docs/superpowers/as-built/2026-12-15-nh-270-local-model-bakeoff.md). A Mac
    /// that already has an earlier default keeps it until the user downloads this one (`LocalModelChoice`).
    public static func defaultLocalModel(physicalMemoryBytes: UInt64) -> String {
        let gb: UInt64 = 1 << 30
        // The same Qwen3.5 9B: Ollama's MLX build is twice as fast but holds 11 GB; the llama.cpp build holds 4.8 GB.
        if physicalMemoryBytes >= 24 * gb { return "qwen3.5:9b" }
        return physicalMemoryBytes >= 12 * gb ? "qwen3.5:9b-q4_K_M" : "qwen2.5:3b-instruct"
    }

    public var resolvedLocalModel: String {
        localModel ?? AppConfig.defaultLocalModel(physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory)
    }

    /// The model a task runs on (`id`, what prices it) and how a bench report names the run (`label`): the agent harness
    /// runs `agentModel` at `agentEffort`, the classic Claude loop `intentModel`, the local backend its model (plan A2).
    public var taskModel: (id: String, label: String) {
        switch effectiveBackend {
        case .local: return (resolvedLocalModel, resolvedLocalModel + " (local)")
        case .off: return ("-", "-")
        case .claude:
            guard agentHarness == .agent else { return (intentModel, intentModel + " (classic harness)") }
            let a = agentSettings
            return (a.model, a.model + " (agent harness, effort \(a.effort)" + (a.speed == nil ? ")" : ", fast)"))
        }
    }
}

/// The `skillAutonomy` key: `{"sends": "countdown", "reads_private": "auto", ...}`, a consequence class to `ask`,
/// `countdown` or `auto`. A class left out, or given an unknown value, keeps `SkillPolicy.safe`'s value; an unknown class
/// is ignored; `pays` and `deletes` are `ask` whatever the file says (plan section 5).
public struct SkillAutonomySetting: Codable, Equatable, Sendable {
    public private(set) var byClass: [Consequence: Autonomy]

    public init(_ set: [Consequence: Autonomy] = [:]) {
        var byClass = SkillPolicy.safe.byClass
        for (c, a) in set where c != .pays && c != .deletes { byClass[c] = a }
        self.byClass = byClass
    }

    /// A value that is not a string reads as nil, so one bad entry never fails the rest.
    private struct Lenient: Decodable {
        let value: String?
        init(from decoder: Decoder) throws { value = try? decoder.singleValueContainer().decode(String.self) }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode([String: Lenient].self)
        var set: [Consequence: Autonomy] = [:]
        for (key, v) in raw {
            guard let c = Consequence(rawValue: key), let a = v.value.flatMap(Autonomy.init(rawValue:)) else { continue }
            set[c] = a
        }
        self.init(set)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(Dictionary(uniqueKeysWithValues: byClass.map { ($0.key.rawValue, $0.value.rawValue) }))
    }
}
