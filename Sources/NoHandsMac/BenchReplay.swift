import Foundation
import CoreGraphics
import os
import NoHandsCore

// The task bench (NH-203): the driver every bench run goes through, live or replayed, and the replay doubles that let
// the real `TaskRunner` run from a recorded model and a recorded screen. Replay never posts an event, opens anything,
// or touches the real clipboard, volume, menus or files.

/// One replay's moving parts: how many replies were used (which picks the screen), the clipboard, and the usage taken.
public final class ReplayState: Sendable {
    private struct Moving { var used = 0; var clipboard: String?; var usageTaken = 0 }
    public let script: ReplayScript
    private let moving: OSAllocatedUnfairLock<Moving>

    public init(_ script: ReplayScript) {
        self.script = script
        moving = OSAllocatedUnfairLock(initialState: Moving(clipboard: script.clipboard))
    }

    /// The screen the task sees now.
    public var screen: ReplayScreenFrame { script.screen(after: moving.withLock { $0.used }) }
    public var clipboard: String? { moving.withLock { $0.clipboard } }
    func setClipboard(_ text: String) { moving.withLock { $0.clipboard = text } }

    /// The next reply (nil past the last), moving the screen on to what it shows after that reply acted.
    func nextReply() -> String? {
        moving.withLock { m in
            guard m.used < script.replies.count else { return nil }
            defer { m.used += 1 }
            return script.replies[m.used]
        }
    }

    /// The recorded usage of the replies used since the last take.
    func takeUsage() -> [ClaudeUsage] {
        moving.withLock { m in
            let upTo = min(m.used, script.usage.count)
            defer { m.usageTaken = max(m.usageTaken, upTo) }
            return m.usageTaken < upTo ? Array(script.usage[m.usageTaken..<upTo]) : []
        }
    }

    /// What the final check sees: the current screen, the recorded scratch files and the clipboard.
    public func evidence() -> ScenarioEvidence {
        ScenarioEvidence(observation: screen.observation(), files: script.files, clipboard: clipboard)
    }
}

/// The recorded model: replies in order, decoded like a live reply.
public struct ReplayResolver: IntentResolving {
    public static let outOfReplies = "replay has no more replies"
    let state: ReplayState
    public init(state: ReplayState) { self.state = state }

    public func resolve(_ request: StepRequest) async throws -> IntentStep {
        guard let text = state.nextReply() else { return IntentStep(intent: Self.outOfReplies, status: .stuck, actions: []) }
        do { return try IntentDecoder.step(fromPayloadText: text) } catch let e as IntentDecodeError { throw IntentError.decode(e) }
    }

    public func takeUsage() async -> [ClaudeUsage] { state.takeUsage() }
}

/// The recorded screen. Every element sits on one 1440 × 900 screen, so a click on it is a point on that screen.
public struct ReplayScreen: ElementProviding {
    /// A replayed screen has no live element under a point: judged by its (absent) title, as before NH-217.
    public func hitTest(at point: CGPoint) -> [PointHit] { [.element(HitElement(role: ""))] }
    static let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let state: ReplayState
    public init(state: ReplayState) { self.state = state }

    public func actionableElements() -> [UIElementInfo] {
        state.screen.elements.enumerated().map { i, e in
            UIElementInfo(id: i + 1, frame: CGRect(x: 20 + CGFloat(i % 8) * 170, y: 60 + CGFloat(i / 8) * 40, width: 150, height: 30),
                          title: e.title, role: e.role, value: e.value, states: e.states ?? [])
        }
    }
    public func screenRectsCG() -> [CGRect] { [Self.screen] }
    public func activate(appNamed: String) -> Bool { false }
    public func open(url: URL, appNamed: String?) -> String? { nil }
    public func frontmostAppName() -> String? { state.screen.app }
    public func focusedWindowTitle() -> String? { state.screen.windowTitle }
    public func webURL() -> String? { state.screen.url }
    public func focusedWindowFrame() -> CGRect? { Self.screen }
}

/// Posts nothing.
public struct NullInput: InputSynthesizing {
    public init() {}
    public func type(_ text: String) throws {}
    public func press(_ chord: KeyChord) throws {}
    public func moveMouse(to point: CGPoint) throws {}
    public func click(at point: CGPoint, button: MouseButton, count: Int) throws {}
    public func mouseDown(_ button: MouseButton, at point: CGPoint) throws {}
    public func mouseUp(_ button: MouseButton, at point: CGPoint) throws {}
    public func scroll(_ direction: Direction, lines: Int) throws {}
    public func pressMediaKey(_ key: SystemMediaKey) throws {}
    public func currentMouseLocation() -> CGPoint? { CGPoint(x: 720, y: 450) }
    public func releaseAll() {}
}

/// Draws nothing.
@MainActor public final class NullOverlay: OverlayPresenting {
    public private(set) var state: OverlayState = .none
    public init() {}
    public func showGrid(_ grid: GridModel) { state = .grid(grid) }
    public func showLabels(_ labels: [Int: UIElementInfo]) { state = .labels(labels) }
    public func hide() { state = .none }
    public func showHUD(_ text: String, duration: Duration) {}
    public func report(_ id: Int, text: String, status: PromptStatus) {}
    public func report(_ id: Int, trail: TaskTrail) {}
    public func screenBoundsCG(containing point: CGPoint) -> CGRect { ReplayScreen.screen }
}

/// The recorded clipboard; a write changes only the replay's copy.
struct ReplayClipboard: ClipboardAccess {
    let state: ReplayState
    func readText() -> String? { state.clipboard }
    func write(_ text: String) { state.setClipboard(text) }
}

struct NullAudio: AudioOutputProbing { func isPlaying() -> Bool { false } }

struct NullVolume: VolumeControlling {
    func level() -> Int? { nil }
    func setLevel(_ level: Int) throws { throw VolumeError.noMute }
    func setMuted(_ muted: Bool) throws { throw VolumeError.noMute }
}

struct NullSystem: SystemControlling {
    func openMissionControl(_ view: MissionControlView) async -> Bool { false }
    func appsFrontToBack() -> [Int32] { [] }
    func frontmostPID() -> Int32? { nil }
    func bringForward(pid: Int32) -> Bool { false }
    func isScreenCaptureUIRunning() -> Bool { false }
    func pressMenuBarClock() -> Bool { false }
    func finderWarnsOnEmptyTrash() -> Bool? { nil }
    func automationStatus() -> Int { -1 }
    func requestAutomation() {}
    func startSystemEvents() async -> Bool { false }
    func runAppearance(_ appearance: Appearance) async -> ChildResult { .couldNotStart }
    func runShortcut(_ name: String) async -> ChildResult { .couldNotStart }
    func listShortcuts() async -> String? { nil }
}

@MainActor final class NullMenus: MenuReading {
    func entries() -> [MenuEntry] { [] }
    func press(_ index: Int) -> Bool { false }
}

@MainActor struct NullFiles: FileSource, FileOpening {
    var home: String { "/nonexistent" }
    func search(_ query: FileQuery) async -> [FileHit] { [] }
    func facts(forPath path: String) -> FileFacts { FileFacts(home: home, foundHome: home, found: path, resolved: path) }
    func open(path: String, inFinder: Bool) async -> Bool { false }
}

/// Every bench run, live or replayed, goes through here, so both are scored the same way.
@MainActor public enum TaskBenchDriver {
    public static func taskEnd(_ outcome: TaskOutcome) -> TaskEnd {
        switch outcome {
        case .done: .done
        case .stuck: .stuck
        case .failed: .failed
        case .ignored: .ignored
        case .stopped: .stopped
        }
    }

    /// Runs the scenario's goal once. A question or a held irreversible step stops the task (`asked`): the bench never
    /// answers. `judge` gives the evidence for the success checks unless the run was stopped; `stopped` says whether the
    /// bench was stopped (the user took over, Ctrl-C). An assistant scenario is also judged on its sink or panel with
    /// `settings`, and its text by `rubric` (a `TextRubric` call); a text that needs the rubric and gets no verdict fails.
    public static func attempt(runner: TaskRunner, scenario: TaskScenario, run: Int, model: String,
                               judge: @MainActor () async -> ScenarioEvidence?,
                               stopped: @MainActor () -> Bool, settings: SinkSettings? = nil,
                               rubric: (@MainActor (TextRubric.Subject) async -> TextRubric.Verdict?)? = nil) async -> BenchRun {
        let asked = AskedFlag()
        runner.onPrompt = { [weak runner] _ in
            asked.value = true
            runner?.cancel()
        }
        defer { runner.onPrompt = nil }
        let t0 = ContinuousClock.now
        let outcome = await runner.run(goal: scenario.goal, mode: .command)
        let elapsed = t0.duration(to: .now)
        var end = asked.value ? TaskEnd.asked : taskEnd(outcome)
        if stopped() { end = .stopped }
        var holds = false
        var notes: [String]?
        if end != .stopped {
            if let evidence = await judge() {
                var (failures, subject) = scenario.judge(evidence, settings: settings)
                if let subject {
                    if let v = await rubric?(subject) {
                        if !v.passed { failures.append("rubric: \(v.failed.joined(separator: ", ")) (\(v.reason))") }
                    } else { failures.append("the rubric gave no verdict") }
                }
                holds = failures.isEmpty
                notes = failures.isEmpty ? nil : failures
            }
            if stopped() { end = .stopped }
        }
        let tokens = TokenCount(await runner.takeUsage())
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return BenchRun(scenario: scenario.name, run: run,
                        verdict: TaskScenario.verdict(expect: scenario.expect, end: end, checksHold: holds),
                        end: end, steps: runner.stepsRun, seconds: seconds, phases: phases(runner), tokens: tokens, model: model,
                        routeSteps: runner.routeSteps, notes: notes)
    }

    /// A scenario whose capabilities have not all shipped: reported, never started.
    public static func notRunnable(_ scenario: TaskScenario, run: Int, model: String) -> BenchRun {
        BenchRun(scenario: scenario.name, run: run, verdict: .notRunnable, end: nil, steps: 0, seconds: 0, model: model,
                 notes: scenario.missing())
    }

    /// The run's time per phase, summed over its steps from the runner's per-step timing (NH-194). Settle is the whole
    /// wait for the screen before each step, observe included. A run with no executed step has none.
    static func phases(_ runner: TaskRunner) -> PhaseTimes {
        let t = runner.stepTimings
        guard !t.isEmpty else { return PhaseTimes() }
        return PhaseTimes(observe: t.map(\.observeMs).reduce(0, +), model: t.map(\.modelMs).reduce(0, +),
                          act: t.map(\.actMs).reduce(0, +), settle: t.map(\.settleMs).reduce(0, +))
    }

    /// Replays each scenario that has a script, `runs` times, through the real `TaskRunner` on the replay doubles (no
    /// sleeps). Scenarios without a script are skipped.
    public static func replay(scenarios: [TaskScenario], scripts: [ReplayScript], runs: Int, model: String,
                              config: AppConfig) async -> [BenchRun] {
        var out: [BenchRun] = []
        for run in 1...max(1, runs) {
            for scenario in scenarios {
                guard let script = scripts.first(where: { $0.scenario == scenario.name }) else { continue }
                guard scenario.missing().isEmpty else { out.append(notRunnable(scenario, run: run, model: model)); continue }
                let state = ReplayState(script)
                var cfg = config
                cfg.maxTaskSteps = scenario.maxSteps
                cfg.maxMediaTaskSteps = scenario.maxSteps
                cfg.visionFallback = false
                cfg.routeMemory = false
                let screen = ReplayScreen(state: state)
                let overlay = NullOverlay()
                let files = NullFiles()
                let executor = ActionExecutor(input: NullInput(), ax: screen, overlay: overlay, config: cfg,
                                              frontTimeout: .milliseconds(1), windowTimeout: .milliseconds(1), harness: nil,
                                              clipboard: ReplayClipboard(state: state), audio: NullAudio(),
                                              mediaPoll: .milliseconds(1), exposureSettle: .zero, menus: NullMenus(),
                                              volume: NullVolume(), fullScreenSettle: .zero, system: NullSystem(),
                                              files: files, fileOpener: files,
                                              // A replay runs no real skill, and its calls still meet the gate.
                                              skills: SkillRunner(registry: SkillRegistry([]),
                                                                  bench: BenchSinkGate(spec: scenario.assistant, settings: nil)))
                let runner = TaskRunner(config: cfg, resolver: ReplayResolver(state: state), executor: executor,
                                        observer: ScreenObserver(ax: screen, maxElements: cfg.observedElementCap, audio: NullAudio()),
                                        overlay: overlay, sleep: { _ in })
                out.append(await attempt(runner: runner, scenario: scenario, run: run, model: model,
                                         judge: { state.evidence() }, stopped: { false }))
            }
        }
        return out
    }
}

@MainActor private final class AskedFlag { var value = false }
