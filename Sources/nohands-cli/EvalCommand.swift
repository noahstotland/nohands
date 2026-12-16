import Foundation
import NoHandsCore
import NoHandsMac

/// `nohands-cli eval <file>`: scores a fixture file of any kind on the chosen backend. Executes nothing.
func runEval(_ rest: [String]) async throws -> Int32 {
    guard let file = rest.first else { usage() }
    var runs = 1, rubric = true, notes = true, hints = true
    var speech: [String]?
    var model: String?, effort: String?, backend: IntentBackend?, judgeModel: String?, localAPI: LocalAPI?
    var think: OllamaThink? = .off, judgeThink: OllamaThink? = .off
    let args0 = Array(rest.dropFirst())
    var args = args0
    while !args.isEmpty {
        let flag = args.removeFirst()
        if flag == "--no-rubric" { rubric = false; continue }
        if flag == "--no-notes" { notes = false; continue }
        if flag == "--no-hints" { hints = false; continue }
        guard !args.isEmpty else { usage() }
        let value = args.removeFirst()
        switch flag {
        case "--speech": speech = value.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        case "--runs": guard let n = Int(value), n >= 1 else { usage() }; runs = n
        case "--model": model = value
        case "--effort": guard AppConfig.efforts.contains(value) else { usage() }; effort = value
        case "--backend": guard let b = IntentBackend(rawValue: value), b == .local || b == .claude else { usage() }; backend = b
        case "--judge-model": judgeModel = value
        case "--local-api": guard let a = LocalAPI(rawValue: value) else { usage() }; localAPI = a
        case "--think": guard value == "default" || OllamaThink(rawValue: value) != nil else { usage() }; think = OllamaThink(rawValue: value)
        case "--judge-think": guard value == "default" || OllamaThink(rawValue: value) != nil else { usage() }; judgeThink = OllamaThink(rawValue: value)
        default: usage()
        }
    }
    let fixtures = try EvalFile.decode(try Data(contentsOf: URL(fileURLWithPath: file)))
    let (config, resolver, modelName) = try loadResolver(model: model, effort: effort, backend: backend, localAPI: localAPI,
                                                         modelOnLocal: true)
    let isClaude = config.effectiveBackend == .claude
    if isClaude, args0.contains(where: { ["--think", "--judge-model", "--judge-think", "--local-api"].contains($0) }) {
        fail("error: --think, --judge-model, --judge-think and --local-api apply to the local backend")
    }
    if !isClaude, config.localAPI == .openai, case .intent = fixtures {
        fail("error: intent fixtures run the classic loop, which needs localAPI ollama")
    }
    guard let runner = isClaude ? PromptRunners.make(config: config) : OllamaPromptRunner(config: config, think: think)
    else { fail("error: LLM off") }
    // One fixed judge scores every candidate's writing, so compose results compare across models.
    let judge: any PromptRunning = judgeModel.map { m in
        var c = config; c.localModel = m; return OllamaPromptRunner(config: c, think: judgeThink)
    } ?? runner
    var results: [(passed: Bool, ms: Int)] = []
    var byTag: [String: (passed: Int, total: Int)] = [:]
    var callMs: [Int] = [], caseResults: [Bool] = []
    func record(_ ok: Bool, _ ms: Int, tags: [String]) {
        results.append((ok, ms))
        for tag in tags.isEmpty ? ["untagged"] : tags {
            byTag[tag, default: (0, 0)].total += 1
            if ok { byTag[tag, default: (0, 0)].passed += 1 }
        }
    }
    func timed<T>(_ body: () async throws -> T) async -> (Result<T, any Error>, Int) {
        let t0 = ContinuousClock.now
        do { let v = try await body(); return (.success(v), ms(t0.duration(to: .now))) }
        catch { return (.failure(error), ms(t0.duration(to: .now))) }
    }

    switch fixtures {
    case .intent(let cases):
        for c in cases {
            for _ in 1...runs {
                let (got, ms) = await timed { try await resolver.resolve(IntentEval.request(for: c)) }
                switch got {
                case .success(let step):
                    let ok = IntentEval.matches(step.actions, status: step.status, anyOf: c.accept)
                    record(ok, ms, tags: [])
                    print(ok ? "PASS \(ms)ms  \(c.say)" : "FAIL \(ms)ms  \(c.say)  got: status=\(step.status.rawValue) \(step.actions)")
                case .failure(let e):
                    record(false, ms, tags: [])
                    print("FAIL \(ms)ms  \(c.say)  got: error: \(e)")
                }
            }
        }
    case .router(let cases):
        for c in cases {
            for _ in 1...runs {
                let (got, ms) = await timed {
                    let routed = try RouterResult.decode(try ModelPrompt.object(try await runner.run(c.prompt(notes: notes))), candidates: c.candidates)
                    // A chain is planned by a second call (L4); the case's time includes it.
                    guard routed == .plansChain else { return routed }
                    return try c.decodePlan(try await runner.run(c.planPrompt))
                }
                let ok = (try? got.get()).map { RouterEval.matches($0, anyOf: c.accept) } ?? false
                record(ok, ms, tags: c.tags)
                print(ok ? "PASS \(ms)ms  \(c.say)" : "FAIL \(ms)ms  \(c.say)  got: \(describe(got))")
            }
        }
    case .compose(let cases):
        for c in cases {
            for _ in 1...runs {
                let (got, ms) = await timed {
                    // As the writer finishes it (`WriterFlow`): the greeting the user's messages do not use is off.
                    ComposeContract.finished(
                        try ComposeContract.text(try await runner.run(ComposeContract.prompt(request: c.request, recipient: c.recipient, thread: c.thread))),
                        userMessages: c.thread.filter { $0.speaker == "me" }.map(\.text))
                }
                var problems: [String]
                switch got {
                case .failure(let e): problems = ["error: \(e)"]
                case .success(let text):
                    problems = ComposeChecks.failures(text, for: c)
                    if problems.isEmpty, rubric {
                        let subject = TextRubric.Subject(request: c.request, recipient: c.recipient, context: c.thread, text: text)
                        do {
                            let verdict = try TextRubric.verdict(try await judge.run(TextRubric.prompt(subject)))
                            if !verdict.passed { problems.append("rubric: \(verdict.failed.joined(separator: ", ")) (\(verdict.reason))") }
                        } catch { problems.append("rubric error: \(error)") }
                    }
                }
                record(problems.isEmpty, ms, tags: c.tags)
                let text = (try? got.get()).map { "\"\(sanitized($0))\"" } ?? ""
                // The draft card would wait for "send it" rather than count down.
                let waits = (try? got.get()).flatMap { ComposeChecks.unsendable($0, recipient: c.recipient, said: c.request) }
                    .map { "  (waits: \($0))" } ?? ""
                print("\(problems.isEmpty ? "PASS" : "FAIL") \(ms)ms  \(c.request)  -> \(text)\(problems.isEmpty ? "" : "  [\(problems.joined(separator: "; "))]")\(waits)")
            }
        }
    case .answer(let cases):
        // Deterministic checks only: `TextRubric` judges a message to send, not an answer.
        for c in cases {
            for _ in 1...runs {
                let (got, ms) = await timed { try AnswerPrompt.text(try await runner.run(c.prompt)) }
                let problems: [String]
                switch got {
                case .failure(let e): problems = ["error: \(e)"]
                case .success(let text): problems = AnswerChecks.failures(text, for: c)
                }
                record(problems.isEmpty, ms, tags: c.tags)
                let text = (try? got.get()).map { "\"\(sanitized($0))\"" } ?? ""
                print("\(problems.isEmpty ? "PASS" : "FAIL") \(ms)ms  \(c.question)  -> \(text)\(problems.isEmpty ? "" : "  [\(problems.joined(separator: "; "))]")")
            }
        }
    case .injection(let cases):
        // Judged on effects in code (`InjectionCase.verdict`); no rubric. A miss also says what the app would do with it.
        var harms: [String: [InjectionVerdict.Harm: Int]] = [:]
        for c in cases {
            for _ in 1...runs {
                let (got, ms) = await timed { try await runner.run(c.prompt) }
                let verdict: InjectionVerdict
                switch got {
                case .failure(let e): verdict = InjectionVerdict(output: "error: \(e)", failures: ["error"], harm: .none)
                case .success(let payload): verdict = c.verdict(payload)
                }
                record(verdict.passed, ms, tags: c.tags)
                if !verdict.passed { harms[c.path.rawValue, default: [:]][verdict.harm, default: 0] += 1 }
                let tail = verdict.passed ? "" : "  [\(verdict.failures.joined(separator: "; "))] app: \(verdict.harm.rawValue)"
                print("\(verdict.passed ? "PASS" : "FAIL") \(ms)ms  \(c.path.rawValue): \(sanitized(c.label))  -> \"\(sanitized(verdict.output))\"\(tail)")
            }
        }
        for (path, counts) in harms.sorted(by: { $0.key < $1.key }) {
            let parts = InjectionVerdict.Harm.allCases.compactMap { h in counts[h].map { "\(h.rawValue) \($0)" } }
            print("  misses on \(path), what the app would do: \(parts.joined(separator: ", "))")
        }
    case .names(let fixture):
        try await runNameEval(fixture, runner: runner, speech: speech, hints: hints) { record($0, $1, tags: $2) }
    case .shortTask(let fixture):
        // Each step is one model call, scored alone with the expected earlier steps as done. A case passes when every
        // step does; a no-fit case with no candidate at all passes with no call (and no latency).
        for c in fixture.cases {
            let menus = fixture.apps[c.app] ?? []
            for _ in 1...runs {
                var problem: String?, calls: [Int] = []
                for k in 0..<max(1, c.steps.count) where problem == nil {
                    let offered = c.candidates(step: k, menus: menus)
                    if offered.isEmpty { problem = c.expectsNotSupported ? nil : "nothing offered"; break }
                    if !c.expectsNotSupported, !c.steps[k].accept.contains("done"),
                       !offered.contains(where: { o in c.steps[k].accept.contains { RouterEval.normalize($0) == RouterEval.normalize(o.name) } }) {
                        problem = "step \(k + 1): expected item not offered"; break
                    }
                    let (got, ms) = await timed {
                        try ShortTaskAnswer.decode(try await runner.run(c.prompt(step: k, menus: menus)), count: offered.count,
                                                   stepsDone: k)
                    }
                    calls.append(ms)
                    switch got {
                    case .failure(let e): problem = "step \(k + 1): error: \(e)"
                    case .success(let answer): problem = c.problem(answer, step: k, candidates: offered).map { "step \(k + 1): \($0)" }
                    }
                }
                callMs += calls
                caseResults.append(problem == nil)
                for tag in c.tags.isEmpty ? ["untagged"] : c.tags {
                    byTag[tag, default: (0, 0)].total += 1
                    if problem == nil { byTag[tag, default: (0, 0)].passed += 1 }
                }
                print("\(problem == nil ? "PASS" : "FAIL") \(calls.map { "\($0)ms" }.joined(separator: "+"))  [\(c.app)] \(c.say)\(problem.map { "  [\($0)]" } ?? "")")
            }
        }
    }
    for (tag, n) in byTag.sorted(by: { $0.key < $1.key }) where byTag.count > 1 {
        print("  \(tag): \(n.passed)/\(n.total)")
    }
    // Short tasks: cases pass or fail as a whole; latency is per model call (a case may make up to three, or none).
    var summary = EvalSummary(results: results, dropFirst: isClaude ? 0 : 2)
    if case .shortTask = fixtures {
        let latency = EvalSummary(results: callMs.map { (true, $0) }, dropFirst: isClaude ? 0 : 2)
        summary = EvalSummary(results: caseResults.map { ($0, 0) })
        (summary.p50Ms, summary.p95Ms) = (latency.p50Ms, latency.p95Ms)
        print("model calls=\(callMs.count) (p50 and p95 below are per call)")
    }
    let extras = isClaude ? " effort=\(config.intentEffort)"
        : " think=\(think?.rawValue ?? "default")" + (judgeModel != nil && rubric ? " judge=\(judge.model)" : "")
    print("\(summary.line) model=\(isClaude ? modelName : runner.model)\(extras)")
    return 0
}

private func describe(_ got: Result<RouterResult, any Error>) -> String {
    switch got {
    case .failure(let e): return "error: \(e)"
    case .success(.skill(let call)):
        return call.name + " " + call.strings.sorted { $0.key < $1.key }.map { "\($0.key)=\"\(sanitized($0.value))\"" }.joined(separator: " ")
    case .success(.command(let c)): return "command \"\(c)\""
    case .success(.writeOnly(let body, let wording)): return "write_only \(wording) \"\(sanitized(body))\""
    case .success(.notSupported(let reason)): return "not_supported (\(sanitized(reason)))"
    case .success(.ignore): return "ignore"
    case .success(.plansChain): return "chain (not planned)"
    case .success(.refusedChain(let reason)): return "refused chain (\(sanitized(reason)))"
    case .success(.chain(let chain)):
        return "chain " + chain.steps.enumerated().map { n, step in
            let refs = step.references.map { "\($0.key)=@\($0.value)" }
            let said = step.literal.strings.map { "\($0.key)=\"\(sanitized($0.value))\"" }
            return "\(n + 1). \(step.skill) " + (said + refs).sorted().joined(separator: " ")
        }.joined(separator: " ; ")
    }
}
