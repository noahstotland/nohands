import Foundation
import AppKit
import CoreGraphics
import CoreText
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
        let names = Set(scenarios.map(\.name))
        for s in scripts where !names.contains(s.scenario) { fail("\(replay): no chosen scenario named \(sanitized(s.scenario))") }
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
    var config = loaded.config
    config.stopOnUserInput = true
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

        for n in 1...runs {
            for sc in scenarios {
                func skipped(_ v: ScenarioVerdict) -> BenchRun {
                    BenchRun(scenario: sc.name, run: n, verdict: v, end: nil, steps: 0, seconds: 0, model: loaded.model)
                }
                if control.stop { out.append(skipped(.notRun)); continue }
                print("\n[run \(n)] \(sanitized(sc.name)): \(sanitized(sc.goal))")
                for f in sc.files { writeScratchFile(f, in: scratchURL) }
                let savedClipboard = clipboard.readText()
                let wasRunning = isRunning(sc.start)
                var cfg = config
                cfg.maxTaskSteps = sc.maxSteps
                cfg.maxMediaTaskSteps = sc.maxSteps
                let executor = ActionExecutor(input: synth, ax: AXQuery(), overlay: overlay, config: cfg, harness: harness)
                defer {
                    if let saved = savedClipboard, clipboard.readText() != saved { clipboard.write(saved) }
                }

                let started: Bool
                switch sc.start {
                case .app(let name): started = AXQuery().activate(appNamed: name)
                case .url(let url): started = AXQuery().open(url: url, appNamed: nil) != nil
                }
                var ready = false
                var startWindow: (app: String, title: String)?
                if started {
                    let polled = await looker.poll(for: .seconds(20)) { o in
                        TaskScenario.startHolds(sc.start, in: o) && sc.ready.allSatisfy { $0.holds(in: o) }
                    }
                    ready = polled.held
                    startWindow = (polled.last.observation.app, polled.last.observation.windowTitle)
                }
                if control.stop { out.append(skipped(.stopped)); continue }
                guard ready else {
                    out.append(skipped(.startFailed))
                    print("start-failed  (\(started ? "start state not reached in 20 s" : "could not start"))")
                    await cleanUp(sc, executor: executor, looker: looker, wasRunning: wasRunning, startWindow: startWindow, control: control)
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
                await cleanUp(sc, executor: executor, looker: looker, wasRunning: wasRunning, startWindow: startWindow, control: control)
                if !control.stop { try? await Task.sleep(for: .seconds(2)) }
            }
        }
    }
    return (out, loaded.model, control.stop)
}

/// Puts the Mac back after a scenario. Nothing that posts input runs once the user has taken over. `closeWindow` never
/// closes the window that was in front when the scenario started (it may be the user's), or one in another app.
@MainActor private func cleanUp(_ sc: TaskScenario, executor: ActionExecutor, looker: Looker, wasRunning: Bool,
                                startWindow: (app: String, title: String)?, control: SuiteControl) async {
    guard !control.tookOver else { return }
    let commandW = Action.pressKey(KeyChord(.w, [.command]))
    for step in sc.cleanup {
        switch step {
        case .escape: _ = await executor.execute([.pressKey(KeyChord(.escape))])
        case .closeTab: _ = await executor.execute([commandW])
        case .closeWindow:
            let front = await looker.fresh().observation
            let before = front.app
            if case .app(let name) = sc.start, before.range(of: name, options: .caseInsensitive) == nil { continue }
            if let start = startWindow, start.app == front.app, start.title == front.windowTitle { continue }
            _ = await executor.execute([commandW])
            try? await Task.sleep(for: .seconds(1))
            // Only a sheet in the same app, right after the bench's own command-W: it discards the scenario's document.
            let seen = await looker.fresh()
            if seen.observation.app == before,
               let button = seen.observation.elements.first(where: { ["Don't Save", "Delete"].contains($0.title) && $0.role.lowercased().contains("button") }) {
                _ = await executor.execute([.click(.label(button.number), button: .left, count: 1)], labels: seen.labels)
            }
        case .quitApp:
            guard !wasRunning, case .app(let name) = sc.start else { continue }
            for app in NSWorkspace.shared.runningApplications where app.localizedName?.range(of: name, options: .caseInsensitive) != nil {
                app.terminate()
            }
        }
        if control.tookOver { return }
        try? await Task.sleep(for: .milliseconds(500))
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
