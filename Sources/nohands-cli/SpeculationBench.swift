import Foundation
import NoHandsCore
import NoHandsMac

/// `speech-bench --speculate [--model ID]` (plan P1): for each file whose released words go to the model, end of speech
/// to first action with speculative start off and on, and to the first words of a draft for a compose request. Needs
/// Ollama on loopback; without the flag the bench calls no model.
///
/// What it composes, all in ms from the true end of speech: the release (endpoint in audio time, recognizer, merge hold,
/// as the bench's "to action"); when the speculative call would have started (the replay's partials run through
/// `SpeculationTracker.replay` with `SpeculativeStart.words`, the app's own rule); and real model calls on the released
/// words (the router, the chain plan when asked for, the writer's first words). Off, the router starts at the release;
/// on, a call on the same words started at a pause finishes at `start + router`, never before the release. What it
/// leaves out: the action's own time (the same either way), the contact and thread reads before a draft, the recognizer
/// and the model sharing the machine while both run, and Ollama's cache warmed by a cancelled call.
struct SpeculationBench {
    struct Row {
        var file: String
        var releaseMs: Double
        var startMs: Double?
        var routerMs: Double
        var writerMs: Double?
        var route: String
        var cutOff: Bool
        var offMs: Double { releaseMs + routerMs }
        var onMs: Double { startMs.map { max(releaseMs, $0 + routerMs) } ?? offMs }
    }

    let config: AppConfig
    let grammar: CommandGrammar
    let router: OllamaPromptRunner
    let writer: OllamaStreamingPromptRunner
    private(set) var rows: [Row] = []
    private(set) var failures = 0

    init(config: AppConfig, grammar: CommandGrammar) {
        self.config = config
        self.grammar = grammar
        router = OllamaPromptRunner(config: config)
        writer = OllamaStreamingPromptRunner(config: config)
    }

    /// One warm-up call, so the first file does not pay for loading the model.
    func warmUp() async -> Bool {
        let request = RouterRequest(say: "what's on my calendar tomorrow", app: "Finder", grammar: grammar, frontmost: nil)
        return (try? await router.run(request.prompt)) != nil
    }

    mutating func measure(_ entry: SpeechCorpusEntry, report: EndpointReplay.Report, released: String, releaseMs: Double) async {
        let mode = entry.mode ?? .command
        let attention = config.attentionGate
        let said = Steering.words(released, attention: attention)
        let start = SpeculationTracker.replay(report.partials.map { ($0.partial, $0.atMs) }, released: said, releasedAt: releaseMs,
                                              said: { Steering.words($0.text, attention: attention) },
                                              eligible: { SpeculativeStart.words($0, mode: mode, grammar: grammar, attention: attention,
                                                                                 macros: config.macros, frontmost: entry.app) })
        let request = RouterRequest(say: said, app: "Finder", grammar: grammar, frontmost: entry.app)
        do {
            let t0 = ContinuousClock.now
            var result = try request.decode(try await router.run(request.prompt))
            if result == .plansChain { result = try request.decodePlan(try await router.run(request.planPrompt)) }
            let routerMs = Self.ms(t0.duration(to: .now))
            let step = RouterStep.from(result)
            var writerMs: Double?
            switch step {
            case .write(_, _, let call): writerMs = await firstWords(said, recipient: call?.text("recipient") ?? "")
            case .runSkill(let call) where Writer.needsRecipient(call):
                writerMs = await firstWords(said, recipient: call.text("recipient") ?? "")
            default: break
            }
            rows.append(Row(file: entry.file, releaseMs: releaseMs, startMs: start, routerMs: routerMs, writerMs: writerMs,
                            route: Self.name(step), cutOff: report.cutOff))
        } catch {
            failures += 1
            print("speculate: \(sanitized(entry.file)): model call failed (\(sanitized(error.localizedDescription)))")
        }
    }

    /// The writer's call, from its start to the first words of the draft (no thread: the reads before it are left out).
    private func firstWords(_ request: String, recipient: String) async -> Double? {
        let t0 = ContinuousClock.now
        let first = FirstText()
        _ = try? await writer.run(Writer.prompt(request: request, recipient: recipient, turns: [])) { text in
            if let words = PartialJSON.string("text", in: text), !words.isEmpty { await first.mark(t0) }
        }
        return await first.ms
    }

    private actor FirstText {
        var ms: Double?
        func mark(_ t0: ContinuousClock.Instant) { if ms == nil { ms = SpeculationBench.ms(t0.duration(to: .now)) } }
    }

    static func ms(_ d: Duration) -> Double { Double(d / .microseconds(1)) / 1000 }

    static func name(_ step: RouterStep) -> String {
        switch step {
        case .runSkill(let call): "skill \(call.name)"
        case .runCommand: "command"
        case .write: "write"
        case .runChain: "chain"
        case .planChain: "plan"
        case .tell, .notSupported: "tell"
        case .nothing: "ignore"
        }
    }

    func printReport(verbose: Bool) {
        func p(_ v: [Double], _ q: Int) -> String { LatencyStats.format(LatencyStats.percentile(v, q)) }
        print("")
        print("speculative start (plan P1), model \(router.model), ms from the end of speech; first action = router answer ready")
        if verbose {
            for r in rows {
                let start = r.startMs.map { String(format: "%.0f", $0) } ?? "-"
                print("   \(sanitized(r.file)) release=\(Int(r.releaseMs)) start=\(start) router=\(Int(r.routerMs)) "
                      + "off=\(Int(r.offMs)) on=\(Int(r.onMs)) writer=\(r.writerMs.map { String(Int($0)) } ?? "-") \(r.route)")
            }
        }
        let started = rows.filter { $0.startMs != nil }
        print("   files \(rows.count) (model calls failed: \(failures)), speculative call used on \(started.count), cut-offs \(rows.filter(\.cutOff).count)")
        print("   router call p50=\(p(rows.map(\.routerMs), 50)) p95=\(p(rows.map(\.routerMs), 95))")
        print("   first action, off: p50=\(p(rows.map(\.offMs), 50)) p95=\(p(rows.map(\.offMs), 95))")
        print("   first action, on:  p50=\(p(rows.map(\.onMs), 50)) p95=\(p(rows.map(\.onMs), 95))")
        if !started.isEmpty {
            // Model-free: how much sooner the call starts. With a router under this, its whole time is hidden.
            let head = started.compactMap { r in r.startMs.map { r.releaseMs - $0 } }
            print("   head start (release minus speculative start) p50=\(p(head, 50)) p95=\(p(head, 95)) min=\(LatencyStats.format(head.min()))")
            print("   files it was used on, off: p50=\(p(started.map(\.offMs), 50)) on: p50=\(p(started.map(\.onMs), 50))")
        }
        let drafts = rows.compactMap { r in r.writerMs.map { (off: r.offMs + $0, on: r.onMs + $0) } }
        if !drafts.isEmpty {
            print("   draft words shown (\(drafts.count) compose requests), off: p50=\(p(drafts.map(\.off), 50)) "
                  + "on: p50=\(p(drafts.map(\.on), 50))")
        }
    }
}
