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
    var scenarios: [TaskScenario]
    do { scenarios = try ScenarioFile.load(read(o.file), run: run) } catch { fail("\(o.file): \(sanitized(error.localizedDescription))") }
    if let only = o.only {
        let missing = only.subtracting(scenarios.map(\.name))
        guard missing.isEmpty else { fail("no scenario named \(sanitized(missing.sorted().joined(separator: ", "))) in \(o.file)") }
        scenarios = scenarios.filter { only.contains($0.name) }
    }
    if let tag = o.tag { scenarios = scenarios.filter { $0.tags.contains(tag) } }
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
        let live = await runLiveBench(scenarios, runs: o.runs, modelOverride: o.model, scratch: scratch)
        (runs, model, stopped) = (live.runs, live.model, live.stopped)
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
                                     scratch: String) async -> (runs: [BenchRun], model: String, stopped: Bool) {
    let loaded: (config: AppConfig, resolver: any IntentResolving, model: String)
    do { loaded = try loadResolver(model: modelOverride) } catch { fail("error: \(error)") }
    let config = loaded.config
    guard Permissions.accessibilityGranted(prompt: false) else {
        fail("Accessibility permission is not granted to this process (or its terminal). Enable it in System Settings > Privacy & Security > Accessibility, then rerun.")
    }
    let scratchURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(scratch)
    guard !FileManager.default.fileExists(atPath: scratchURL.path) else { fail("\(scratchURL.path) already exists") }
    do { try FileManager.default.createDirectory(at: scratchURL, withIntermediateDirectories: false) }
    catch { fail("cannot make \(scratchURL.path): \(error.localizedDescription)") }
    defer { try? FileManager.default.removeItem(at: scratchURL) }

    print("task-bench: \(scenarios.count) scenarios x \(runs) runs (model=\(loaded.model), mac=\(macModel()), scratch ~/\(scratch))")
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
                let executor = ActionExecutor(input: synth, ax: AXQuery(), overlay: overlay, config: cfg, harness: harness)
                defer { savedClipboard.restore() }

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
                    // Every window the app shows before the task is someone else's: cleanup never closes one.
                    if case .app(let name) = sc.start { facts.windowsBefore = appWindows(named: name) }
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
                let result = await TaskBenchDriver.attempt(
                    runner: runner, scenario: sc, run: n, model: loaded.model,
                    judge: {
                        let seen = await looker.poll(for: .seconds(3)) { o in
                            let e = ScenarioEvidence(observation: o, files: scratchFiles(scratchURL), clipboard: clipboard.readText())
                            return sc.success.allSatisfy { $0.holds(in: e) }
                        }.last
                        return ScenarioEvidence(observation: seen.observation, files: scratchFiles(scratchURL), clipboard: clipboard.readText())
                    },
                    stopped: { control.stop })
                control.runner = nil
                out.append(result)
                print("\(result.verdict.rawValue)  end=\(result.end?.rawValue ?? "-")  steps=\(result.steps)  \(String(format: "%.1f", result.seconds)) s")
                await cleanUp(sc, executor: executor, looker: looker, facts: facts, control: control)
                if !control.stop { try? await Task.sleep(for: .seconds(2)) }
            }
        }
    }
    return (out, loaded.model, control.stop)
}

/// What cleanup needs to know about a scenario's start.
@MainActor private struct StartFacts {
    var wasRunning: Bool
    /// The browser a URL start opened in.
    var browser: String
    var started = false
    /// The start app's windows just before the task, by Accessibility identity (titles change).
    var windowsBefore: [AXUIElement] = []
}

/// Puts the Mac back after a scenario, touching only what the scenario opened. Nothing that posts input runs once the
/// user has taken over, or when the start failed.
/// - `closeWindow`: only while the start app is in front, and only on a focused window that was not there before the
///   task. If closing it shows a save sheet on that same window, the sheet's `Don't Save` or `Delete` discards the
///   scenario's own document.
/// - `closeTab`: only while the start browser is in front showing the start page's site or a page the checks name.
/// - `escape`: only while the start app or browser is in front.
/// - `quitApp`: only an app that was not running before the scenario.
@MainActor private func cleanUp(_ sc: TaskScenario, executor: ActionExecutor, looker: Looker, facts: StartFacts,
                                control: SuiteControl) async {
    let commandW = Action.pressKey(KeyChord(.w, [.command]))
    let startApp: String
    switch sc.start {
    case .app(let name): startApp = name
    case .url: startApp = facts.browser
    }
    func inFront(_ name: String) -> Bool {
        NSWorkspace.shared.frontmostApplication?.localizedName?.range(of: name, options: .caseInsensitive) != nil
    }
    for step in sc.cleanup {
        if control.tookOver { return }
        switch step {
        case .escape:
            guard facts.started, inFront(startApp) else { continue }
            _ = await executor.execute([.pressKey(KeyChord(.escape))])
        case .closeTab:
            guard facts.started, case .url(let start) = sc.start, inFront(facts.browser),
                  let page = await looker.fresh().observation.url, scenarioPage(page, start: start, checks: sc.success) else { continue }
            _ = await executor.execute([commandW])
        case .closeWindow:
            guard facts.started, inFront(startApp), let window = focusedWindow(appNamed: startApp),
                  !facts.windowsBefore.contains(where: { CFEqual($0, window) }) else { continue }
            _ = await executor.execute([commandW])
            try? await Task.sleep(for: .seconds(1))
            // Still open and focused: a save sheet on the scenario's own window.
            guard !control.tookOver, inFront(startApp), let still = focusedWindow(appNamed: startApp), CFEqual(still, window) else { continue }
            let seen = await looker.fresh()
            if let button = seen.observation.elements.first(where: {
                ["Don't Save", "Delete"].contains($0.title) && $0.role.lowercased().contains("button")
            }) {
                _ = await executor.execute([.click(.label(button.number), button: .left, count: 1)], labels: seen.labels)
            }
        case .quitApp:
            guard !facts.wasRunning, case .app(let name) = sc.start else { continue }
            for app in NSWorkspace.shared.runningApplications where app.localizedName?.range(of: name, options: .caseInsensitive) != nil {
                app.terminate()
            }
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

private func axApp(named name: String) -> AXUIElement? {
    NSWorkspace.shared.runningApplications.first { $0.localizedName?.range(of: name, options: .caseInsensitive) != nil }
        .map { AXUIElementCreateApplication($0.processIdentifier) }
}

private func appWindows(named name: String) -> [AXUIElement] {
    guard let app = axApp(named: name) else { return [] }
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success else { return [] }
    return (value as? [AXUIElement]) ?? []
}

private func focusedWindow(appNamed name: String) -> AXUIElement? {
    guard let app = axApp(named: name) else { return nil }
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
          let v = value, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
}

/// Every item on the clipboard with all its types, put back after the scenario if anything changed it.
@MainActor private struct ClipboardSnapshot {
    let items: [[NSPasteboard.PasteboardType: Data]]
    let changeCount: Int
    init() {
        let pb = NSPasteboard.general
        changeCount = pb.changeCount
        items = (pb.pasteboardItems ?? []).map { item in
            Dictionary(item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }, uniquingKeysWith: { a, _ in a })
        }
    }
    func restore() {
        let pb = NSPasteboard.general
        guard pb.changeCount != changeCount else { return }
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
    return NSWorkspace.shared.runningApplications.contains { $0.localizedName?.range(of: name, options: .caseInsensitive) != nil }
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
