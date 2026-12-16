import Foundation
import AppKit
import CoreGraphics
import CoreText
import ApplicationServices
import NoHandsCore
import NoHandsMac

/// `task-bench`'s flags.
private struct BenchOptions {
    var file = "scripts/task-bench.json"
    var runs = 1
    var only: Set<String>?
    var tag: String?
    var model: String?
    var loop = "current"
    var prices: String?
    var json: String?
    var away = false
    var replay: String?
    var compare: (String, String)?
    var check = false
    var sinks: String?
    /// `--no-pixel-tools`: the agent harness without the computer-use toolset, for V6's comparison.
    var pixelTools = true

    static func parse(_ args: [String]) -> BenchOptions {
        var o = BenchOptions()
        var positional: [String] = []
        var i = 0
        func value() -> String {
            guard i + 1 < args.count else { usage() }
            i += 1
            return args[i]
        }
        while i < args.count {
            switch args[i] {
            case "--runs": guard let n = Int(value()), (1...100).contains(n) else { usage() }; o.runs = n
            case "--only": o.only = Set(value().split(separator: ",").map { String($0) })
            case "--tag": o.tag = value()
            case "--model": o.model = value()
            case "--loop": o.loop = value()
            case "--prices": o.prices = value()
            case "--json": o.json = value()
            case "--replay": o.replay = value()
            case "--away": o.away = true
            case "--check": o.check = true
            case "--sinks": o.sinks = value()
            case "--no-pixel-tools": o.pixelTools = false
            case "--compare": let a = value(); o.compare = (a, value())
            default:
                if args[i].hasPrefix("--") { usage() }
                positional.append(args[i])
            }
            i += 1
        }
        guard positional.count <= 1 else { usage() }
        if let p = positional.first { o.file = p }
        return o
    }
}

private func read(_ path: String) -> Data {
    do { return try Data(contentsOf: URL(fileURLWithPath: path)) } catch { fail("cannot read \(path): \(error.localizedDescription)") }
}

private func today() -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withFullDate]
    f.timeZone = .current
    return f.string(from: Date())
}

/// `nohands-cli task-bench`: runs the chosen scenarios N times and prints the scores as a table (and JSON with
/// `--json`); `--replay` runs them from a recording instead; `--compare a.json b.json` prints the difference.
/// Exit status: 0 when the bench ran to the end, 2 when it was stopped, 1 for a bad file or flag.
@MainActor func runTaskBench(_ args: [String]) async -> Int32 {
    let o = BenchOptions.parse(args)
    if let (a, b) = o.compare {
        do {
            print(BenchComparison.table(a: try BenchReport.decode(read(a)), b: try BenchReport.decode(read(b))))
            return 0
        } catch { fail("\(error.localizedDescription)") }
    }

    let run = Int(Date().timeIntervalSince1970)
    let sinks = loadSinkSettings(o.sinks)
    var scenarios: [TaskScenario]
    do { scenarios = try ScenarioFile.load(read(o.file), run: run, sinks: sinks ?? SinkSettings(ownAddress: "")) }
    catch { fail("\(o.file): \(sanitized(error.localizedDescription))") }
    if let only = o.only {
        let missing = only.subtracting(scenarios.map(\.name))
        guard missing.isEmpty else { fail("no scenario named \(sanitized(missing.sorted().joined(separator: ", "))) in \(o.file)") }
        scenarios = scenarios.filter { only.contains($0.name) }
    }
    if let tag = o.tag { scenarios = scenarios.filter { $0.tags.contains(tag) } }
    if o.check { return checkScenarios(scenarios, scratch: ScenarioFile.scratchName(run: run)) }
    let prices: PriceTable
    do { prices = try o.prices.map { try PriceTable.loading(read($0)) } ?? .builtIn } catch { fail("\(error.localizedDescription)") }

    var runs: [BenchRun]
    var model: String
    var stopped = false
    if let replay = o.replay {
        let scripts: [ReplayScript]
        do { scripts = try BenchRecording.load(read(replay)) } catch { fail("\(replay): \(sanitized(error.localizedDescription))") }
        let names = try? Set(ScenarioFile.load(read(o.file), run: run).map(\.name))
        for s in scripts where names?.contains(s.scenario) != true { fail("\(replay): no scenario named \(sanitized(s.scenario)) in \(o.file)") }
        scenarios = scenarios.filter { s in scripts.contains { $0.scenario == s.name } }
        guard !scenarios.isEmpty else { fail("no scenarios to replay") }
        model = o.model ?? AppConfig().intentModel
        print("task-bench replay: \(scenarios.count) scenarios x \(o.runs) runs (recording \(replay), priced as \(sanitized(model)))")
        runs = await TaskBenchDriver.replay(scenarios: scenarios, scripts: scripts, runs: o.runs, model: model, config: AppConfig())
        for r in runs { print("[run \(r.run)] \(sanitized(r.scenario)): \(r.verdict.rawValue)  steps=\(r.steps)") }
    } else {
        guard !scenarios.isEmpty else { fail("no scenarios chosen") }
        guard o.away else {
            fail("""
            task-bench drives your screen, keyboard and mouse for a long time. Run it only when you are away from the \
            keyboard, and pass --away to say so. Touching the keyboard or mouse stops it.
            """)
        }
        let scratch = ScenarioFile.scratchName(run: run)
        let unsafe = scenarios.flatMap { s in ScenarioSafety.problems(s, scratch: scratch).map { "\(s.name): \($0)" } }
        guard unsafe.isEmpty else { fail("refusing to run unsafe scenarios:\n" + unsafe.map(sanitized).joined(separator: "\n")) }
        // A scenario whose capability has not shipped is reported, never started.
        let waiting = scenarios.filter { !$0.missing().isEmpty }
        let ready = scenarios.filter { $0.missing().isEmpty }
        let pending = (1...o.runs).flatMap { n in waiting.map { TaskBenchDriver.notRunnable($0, run: n, model: o.model ?? "-") } }
        for s in waiting { print("\(sanitized(s.name)): not runnable yet, needs \(s.missing().joined(separator: ", "))") }
        if ready.contains(where: { $0.assistant?.sink != nil && $0.assistant?.sink != .nothing }), sinks == nil {
            fail("assistant scenarios need your sink settings: write \(SinkSettings.defaultPath) or pass --sinks FILE (see docs/cli.md)")
        }
        if ready.isEmpty {
            (runs, model) = (pending, o.model ?? "-")
        } else {
            let live = await runLiveBench(ready, runs: o.runs, modelOverride: o.model, scratch: scratch, sinks: sinks,
                                          pixelTools: o.pixelTools)
            (runs, model, stopped) = (live.runs + pending, live.model, live.stopped)
        }
    }

    let report = BenchReport(date: today(), loop: o.loop, model: model, runsPerScenario: o.runs, prices: prices, runs: runs)
    print("")
    print(report.table())
    if let path = o.json {
        do { try report.json().write(to: URL(fileURLWithPath: path)) } catch { fail("cannot write \(path): \(error.localizedDescription)") }
        print("report: \(path)")
    }
    return stopped ? 2 : 0
}

/// The live bench: real apps, the configured model, and the user's own input watched the whole time.
@MainActor private func runLiveBench(_ scenarios: [TaskScenario], runs: Int, modelOverride: String?,
                                     scratch: String, sinks: SinkSettings?, pixelTools: Bool) async -> (runs: [BenchRun], model: String, stopped: Bool) {
    let loaded: (config: AppConfig, resolver: any IntentResolving, model: String)
    do { loaded = try loadResolver(model: modelOverride, tasks: true) } catch { fail("error: \(error)") }
    let config = loaded.config
    let judgeRunner = PromptRunners.make(config: config)
    guard Permissions.accessibilityGranted(prompt: false) else {
        fail("Accessibility permission is not granted to this process (or its terminal). Enable it in System Settings > Privacy & Security > Accessibility, then rerun.")
    }
    let scratchURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(scratch)
    guard !FileManager.default.fileExists(atPath: scratchURL.path) else { fail("\(scratchURL.path) already exists") }
    do { try FileManager.default.createDirectory(at: scratchURL, withIntermediateDirectories: false) }
    catch { fail("cannot make \(scratchURL.path): \(error.localizedDescription)") }
    // To the Trash, not deleted: anything the model moved in there can still be got back.
    defer { try? FileManager.default.trashItem(at: scratchURL, resultingItemURL: nil) }

    print("task-bench: \(scenarios.count) scenarios x \(runs) runs (model=\(config.taskModel.label), mac=\(macModel()), scratch ~/\(scratch))")
    let harness = await loadHarness(config)
    print("touch the keyboard or mouse to stop; starting in 3 s...")
    try? await Task.sleep(for: .seconds(3))

    // One synthesizer for every step and cleanup, so the watch knows all of the bench's own events.
    let synth = CGEventInputSynthesizer()
    var out: [BenchRun] = []
    let control = SuiteControl()
    await runOverlay { overlay in
        let interrupt = control.handleInterrupts()
        defer { interrupt.cancel() }
        let watch = UserTakeoverWatch(reader: HIDInputReader(), own: { synth.ownInput() })
        watch.start {
            guard !control.stop else { return }
            print("you took over: stopping the bench")
            control.tookOver = true
            control.stop = true
            control.runner?.cancel()
        }
        defer { _ = watch.finish() }
        let looker = Looker(harness: harness, snapshotMs: config.agentDesktopSnapshotMs, control: control)
        let clipboard = PasteboardClipboard()
        /// URL starts open in Safari, so the web scenarios measure one browser whatever the default is.
        let browser = "Safari"

        for n in 1...runs {
            for sc in scenarios {
                func skipped(_ v: ScenarioVerdict) -> BenchRun {
                    BenchRun(scenario: sc.name, run: n, verdict: v, end: nil, steps: 0, seconds: 0, model: loaded.model)
                }
                if control.stop { out.append(skipped(.notRun)); continue }
                print("\n[run \(n)] \(sanitized(sc.name)): \(sanitized(sc.goal))")
                for f in sc.files { writeScratchFile(f, in: scratchURL) }
                let savedClipboard = ClipboardSnapshot()
                let wasRunning = isRunning(sc.start)
                var cfg = config
                cfg.maxTaskSteps = sc.maxSteps
                cfg.maxMediaTaskSteps = sc.maxSteps
                if !pixelTools { cfg.agentPixelTools = false }
                // Every skill call of the run passes the scenario's sink gate.
                let skills = SkillRunner(registry: .bench(sinks: sinks), policy: cfg.skillPolicy,
                                         bench: BenchSinkGate(spec: sc.assistant, settings: sinks))
                let executor = ActionExecutor(input: synth, ax: AXQuery(), overlay: overlay, config: cfg, harness: harness,
                                              skills: skills)
                // After a takeover the clipboard may hold what the user just copied: leave it.
                defer { if !control.tookOver { savedClipboard.restore() } }

                var facts = StartFacts(wasRunning: wasRunning, browser: browser)
                switch sc.start {
                case .app(let name): facts.started = AXQuery().activate(appNamed: name)
                case .url(let url): facts.started = AXQuery().open(url: url, appNamed: browser) != nil
                }
                var ready = false
                if facts.started {
                    ready = await looker.poll(for: .seconds(20)) { o in
                        TaskScenario.startHolds(sc.start, in: o) && sc.ready.allSatisfy { $0.holds(in: o) }
                    }.held
                    // After the wait, so an app the bench just launched is listed; the front app first.
                    let name = facts.app(of: sc.start)
                    let front = NSWorkspace.shared.frontmostApplication
                    facts.pid = (front?.localizedName?.caseInsensitiveCompare(name) == .orderedSame ? front : runningApp(named: name))?
                        .processIdentifier
                    // Every window the app shows before the task is someone else's: cleanup never closes one. Two
                    // looks a second apart, so windows the app restores just after it opens count too; if either
                    // look fails the list stays unknown and closeWindow does nothing.
                    if ready, case .app = sc.start, let pid = facts.pid, let first = appWindows(pid: pid) {
                        try? await Task.sleep(for: .seconds(1))
                        if let second = appWindows(pid: pid) { facts.windowsBefore = first + second }
                    }
                }
                if control.stop { out.append(skipped(.stopped)); continue }
                guard ready else {
                    out.append(skipped(.startFailed))
                    print("start-failed  (\(facts.started ? "start state not reached in 20 s" : "could not start"))")
                    await cleanUp(sc, executor: executor, looker: looker, facts: facts, control: control)
                    continue
                }

                let observer = ScreenObserver(ax: AXQuery(budget: .milliseconds(1000), maxNodes: 6000),
                                              maxElements: cfg.observedElementCap, harness: harness,
                                              snapshotTimeoutMs: cfg.agentDesktopSnapshotMs)
                let runner = TaskRunner(config: cfg, resolver: loaded.resolver, executor: executor, observer: observer,
                                        overlay: overlay, harness: harness,
                                        screenshots: cfg.visionEnabled ? WindowScreenshotter(ax: AXQuery()) : nil)
                runner.onStep = { i, step, settle, failure in
                    print("step \(i): \(sanitized(step.intent)) -> \(ActionSummary.kinds(step.actions)) (settle \(ms(settle)) ms)\(failure.map { "  failed: \(sanitized($0))" } ?? "")")
                }
                control.runner = runner
                // The model's own steps in an assistant scenario never send from the screen; cleanup is fixed code.
                executor.benchFence = sc.assistant != nil
                let began = Date()
                _ = overlay.takeShownAnswer()   // only this run's answers and teach steps are judged
                _ = overlay.takeShownTeach()
                let result = await TaskBenchDriver.attempt(
                    runner: runner, scenario: sc, run: n, model: loaded.model,
                    judge: {
                        let seen = await looker.poll(for: .seconds(3)) { o in
                            let e = ScenarioEvidence(observation: o, files: scratchFiles(scratchURL), clipboard: clipboard.readText())
                            return sc.success.allSatisfy { $0.holds(in: e) }
                        }.last
                        var items: [SinkItem]?
                        if let a = sc.assistant, let sinks, let reader = a.sink.reader.flatMap({ sinkReaders[$0.rawValue] }) {
                            items = await reader.items(in: a.sink, settings: sinks, since: began)
                        }
                        // The answers the run put on the answer panel (C6); a teach scenario's step lines and mark
                        // labels instead (U2).
                        let panel = sc.assistant?.kind == .teach ? overlay.takeShownTeach() : overlay.takeShownAnswer()
                        return ScenarioEvidence(observation: seen.observation, files: scratchFiles(scratchURL),
                                                clipboard: clipboard.readText(), sinkItems: items, panel: panel)
                    },
                    stopped: { control.stop }, settings: sinks,
                    rubric: { subject in
                        guard let judgeRunner, let answer = try? await judgeRunner.run(TextRubric.prompt(subject)) else { return nil }
                        return try? TextRubric.verdict(answer)
                    })
                control.runner = nil
                executor.benchFence = false
                out.append(result)
                print("\(result.verdict.rawValue)  end=\(result.end?.rawValue ?? "-")  steps=\(result.steps)  \(String(format: "%.1f", result.seconds)) s")
                for note in result.notes ?? [] { print("  \(sanitized(note))") }
                await cleanUp(sc, executor: executor, looker: looker, facts: facts, control: control)
                if !control.stop { try? await Task.sleep(for: .seconds(2)) }
            }
        }
    }
    // Runs carry the model id (it prices them); the report names the model and the harness that ran (plan A2).
    return (out, config.taskModel.label, control.stop)
}

/// What cleanup needs to know about a scenario's start.
@MainActor private struct StartFacts {
    var wasRunning: Bool
    /// The browser a URL start opened in.
    var browser: String
    var started = false
    /// The process of the start app (or the browser a URL start opened in), found by its exact name.
    var pid: pid_t?
    /// The start app's windows just before the task, by Accessibility identity (titles change); nil when unknown.
    var windowsBefore: [AXUIElement]?

    func app(of start: ScenarioStart) -> String {
        if case .app(let name) = start { return name }
        return browser
    }
}

/// Puts the Mac back after a scenario, touching only what the scenario opened. Nothing that posts input runs once the
/// user has taken over or when the start app or page could not be opened; after a start that never reached its start
/// state, `escape` and `closeTab` still run under their in-front checks and `closeWindow` does not (no window list).
/// - `closeWindow`: only while the start app's process is in front, and only on a focused window that was not there
///   before the task. If closing it shows a save sheet on that same window, that sheet's own `Don't Save` or `Delete`
///   button discards the scenario's document.
/// - `closeTab`: only while the start browser is in front showing the start page's site or a page the checks name.
/// - `escape`: only while the start app or browser is in front.
/// - `quitApp`: only an app that was not running before the scenario.
@MainActor private func cleanUp(_ sc: TaskScenario, executor: ActionExecutor, looker: Looker, facts: StartFacts,
                                control: SuiteControl) async {
    let commandW = Action.pressKey(KeyChord(.w, [.command]))
    /// The start app's own process is in front (by pid, so a similarly named app never counts).
    func inFront() -> Bool {
        guard let pid = facts.pid else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }
    for step in sc.cleanup {
        if control.tookOver { return }
        switch step {
        case .escape:
            guard facts.started, inFront() else { continue }
            _ = await executor.execute([.pressKey(KeyChord(.escape))])
        case .closeTab:
            guard facts.started, case .url(let start) = sc.start, inFront(),
                  let page = await looker.fresh().observation.url, scenarioPage(page, start: start, checks: sc.success) else { continue }
            _ = await executor.execute([commandW])
        case .closeWindow:
            guard facts.started, let pid = facts.pid, let before = facts.windowsBefore, inFront(),
                  let window = focusedWindow(pid: pid), !before.contains(where: { CFEqual($0, window) }) else { continue }
            _ = await executor.execute([commandW])
            try? await Task.sleep(for: .seconds(1))
            // Still open and focused: a save sheet on the scenario's own window. Press only that sheet's button.
            guard !control.tookOver, inFront(), let still = focusedWindow(pid: pid), CFEqual(still, window),
                  let button = sheetButton(of: window, titled: ["Don't Save", "Don\u{2019}t Save", "Delete"]) else { continue }
            _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
        case .quitApp:
            guard !facts.wasRunning, let pid = facts.pid else { continue }
            NSRunningApplication(processIdentifier: pid)?.terminate()
        }
        try? await Task.sleep(for: .milliseconds(500))
    }
}

/// Whether the page is one the scenario opened: the start page's site, or a URL a success check names.
private func scenarioPage(_ page: String, start: URL, checks: [ScenarioCheck]) -> Bool {
    func site(_ host: String?) -> String? {
        guard var h = host?.lowercased() else { return nil }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }
    if let here = site(URL(string: page)?.host), here == site(start.host) { return true }
    return checks.contains { if case .urlMatches = $0 { $0.holds(in: ScreenObservation(app: "", windowTitle: "", url: page, mode: .command, elements: [])) } else { false } }
}

/// The running app with exactly this name (any case).
private func runningApp(named name: String) -> NSRunningApplication? {
    NSWorkspace.shared.runningApplications.first { $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame }
}

/// The app's windows, or nil when Accessibility cannot say (busy or just launched).
private func appWindows(pid: pid_t) -> [AXUIElement]? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &value) == .success,
          let windows = value as? [AXUIElement] else { return nil }
    return windows
}

private func focusedWindow(pid: pid_t) -> AXUIElement? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute as CFString, &value) == .success,
          let v = value, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
}

/// A button with one of these titles inside the window's own save sheet; nil when the window shows no sheet.
private func sheetButton(of window: AXUIElement, titled titles: Set<String>) -> AXUIElement? {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
    }
    func children(_ e: AXUIElement) -> [AXUIElement] { attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    func role(_ e: AXUIElement) -> String? { attr(e, kAXRoleAttribute) as? String }
    guard let sheet = children(window).first(where: { role($0) == kAXSheetRole }) else { return nil }
    var queue = [sheet], looked = 0
    while !queue.isEmpty, looked < 300 {
        let e = queue.removeFirst()
        looked += 1
        if role(e) == kAXButtonRole, let title = attr(e, kAXTitleAttribute) as? String, titles.contains(title) { return e }
        queue += children(e)
    }
    return nil
}

/// Every item on the clipboard with all its types, put back after the scenario if anything changed it. A password
/// manager's concealed or transient item is never put back: it was meant to go away.
@MainActor private struct ClipboardSnapshot {
    let items: [[NSPasteboard.PasteboardType: Data]]
    let changeCount: Int
    let restorable: Bool
    init() {
        let pb = NSPasteboard.general
        changeCount = pb.changeCount
        items = (pb.pasteboardItems ?? []).map { item in
            Dictionary(item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }, uniquingKeysWith: { a, _ in a })
        }
        let secret: Set<NSPasteboard.PasteboardType> = [.init("org.nspasteboard.ConcealedType"), .init("org.nspasteboard.TransientType")]
        restorable = !items.contains { !secret.isDisjoint(with: $0.keys) }
    }
    func restore() {
        let pb = NSPasteboard.general
        guard restorable, pb.changeCount != changeCount else { return }
        pb.clearContents()
        guard !items.isEmpty else { return }
        pb.writeObjects(items.map { types in
            let item = NSPasteboardItem()
            for (t, data) in types { item.setData(data, forType: t) }
            return item
        })
    }
}

private func isRunning(_ start: ScenarioStart) -> Bool {
    guard case .app(let name) = start else { return true }
    return runningApp(named: name) != nil
}

private func scratchFiles(_ dir: URL) -> Set<String> {
    Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
}

/// Writes a scenario's start file into the scratch folder: the text as is, or a one-page PDF showing it.
private func writeScratchFile(_ f: ScenarioFileSetup, in dir: URL) {
    let url = dir.appendingPathComponent(f.name)
    switch f.kind {
    case .text: try? Data(f.text.utf8).write(to: url)
    case .pdf:
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        ctx.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: f.text, attributes: [
            .font: CTFontCreateWithName("Helvetica" as CFString, 18, nil)]))
        ctx.textPosition = CGPoint(x: 72, y: 700)
        CTLineDraw(line, ctx)
        ctx.endPDFPage()
        ctx.closePDF()
    }
}

/// Sink readers by the `read:` feature they provide. S2, S3, S5 and S6 add theirs here and the feature's name to
/// `AssistantBench.shipped` in the same PR.
private let sinkReaders: [String: any SinkReading] = [
    AssistantFeature.readMessages.rawValue: MessagesSinkReader(),
    AssistantFeature.readMailDrafts.rawValue: MailDraftsSinkReader(),
    AssistantFeature.readNotes.rawValue: NotesSinkReader(),
    AssistantFeature.readCalendar.rawValue: EventSinkReader(),
    AssistantFeature.readReminders.rawValue: EventSinkReader(),
]

/// The bench's sink settings: the `--sinks` file, else the default file when it exists, else nil. A file that exists
/// but is not valid stops the bench.
private func loadSinkSettings(_ flag: String?) -> SinkSettings? {
    let path = flag ?? (SinkSettings.defaultPath as NSString).expandingTildeInPath
    guard flag != nil || FileManager.default.fileExists(atPath: path) else { return nil }
    do { return try SinkSettings.load(read(path)) } catch { fail("\(path): \(sanitized(error.localizedDescription))") }
}

/// `task-bench --check`: loads the file, runs the safety rules and says which scenarios can run with what has shipped.
/// Needs no Accessibility and runs nothing. Exit 1 when a scenario is unsafe.
private func checkScenarios(_ scenarios: [TaskScenario], scratch: String) -> Int32 {
    var unsafe = 0, waiting = 0
    for s in scenarios {
        let problems = ScenarioSafety.problems(s, scratch: scratch)
        let missing = s.missing()
        unsafe += problems.isEmpty ? 0 : 1
        waiting += missing.isEmpty ? 0 : 1
        let kind = s.assistant.map { " [\($0.kind.rawValue), sink \($0.sink.label)]" } ?? ""
        let state = !problems.isEmpty ? "UNSAFE: " + problems.joined(separator: "; ")
            : missing.isEmpty ? "runnable" : "not runnable yet, needs " + missing.joined(separator: ", ")
        print("\(sanitized(s.name))\(kind): \(sanitized(state))")
    }
    print("\(scenarios.count) scenarios: \(scenarios.count - unsafe - waiting) runnable, \(waiting) not runnable yet, \(unsafe) unsafe")
    return unsafe == 0 ? 0 : 1
}
