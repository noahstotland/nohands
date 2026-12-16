import Foundation

/// Where one bench run's time went, in total milliseconds over its steps; nil when that phase was not measured.
public struct PhaseTimes: Equatable, Sendable, Codable {
    public var observe: Int?
    public var model: Int?
    public var act: Int?
    public var settle: Int?
    public init(observe: Int? = nil, model: Int? = nil, act: Int? = nil, settle: Int? = nil) {
        self.observe = observe; self.model = model; self.act = act; self.settle = settle
    }
}

/// The model calls one run made and their tokens.
public struct TokenCount: Equatable, Sendable, Codable {
    public var calls = 0
    public var input = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var output = 0
    public init(calls: Int = 0, input: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, output: Int = 0) {
        self.calls = calls; self.input = input; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite; self.output = output
    }
    public init(_ usage: [ClaudeUsage]) {
        self.init()
        for u in usage {
            calls += 1
            input = input.saturatingAdd(u.inputTokens); cacheRead = cacheRead.saturatingAdd(u.cacheReadTokens)
            cacheWrite = cacheWrite.saturatingAdd(u.cacheWriteTokens); output = output.saturatingAdd(u.outputTokens)
        }
    }
}

/// One scenario run once.
public struct BenchRun: Equatable, Sendable, Codable {
    public var scenario: String
    public var run: Int
    public var verdict: ScenarioVerdict
    public var end: TaskEnd?
    public var steps: Int
    public var seconds: Double
    public var phases: PhaseTimes
    public var tokens: TokenCount
    public var model: String
    /// Steps replayed from a saved route (NH-213); nil when the run did not start from one.
    public var routeSteps: Int?
    /// Why the result failed its checks, or, for `not-runnable`, the capabilities that have not shipped.
    public var notes: [String]?
    public init(scenario: String, run: Int, verdict: ScenarioVerdict, end: TaskEnd?, steps: Int, seconds: Double,
                phases: PhaseTimes = PhaseTimes(), tokens: TokenCount = TokenCount(), model: String, routeSteps: Int? = nil,
                notes: [String]? = nil) {
        self.scenario = scenario; self.run = run; self.verdict = verdict; self.end = end; self.steps = steps
        self.seconds = seconds; self.phases = phases; self.tokens = tokens; self.model = model; self.routeSteps = routeSteps
        self.notes = notes
    }

    /// Runs the bench itself cut short, could not start, or could not run yet: left out of the rates.
    public var scored: Bool { ![.stopped, .notRun, .startFailed, .notRunnable].contains(verdict) }
}

/// USD per million tokens.
public struct ModelPrice: Equatable, Sendable, Codable {
    public var input: Double
    public var output: Double
    public var cacheWrite: Double
    public var cacheRead: Double
    public init(input: Double, output: Double, cacheWrite: Double, cacheRead: Double) {
        self.input = input; self.output = output; self.cacheWrite = cacheWrite; self.cacheRead = cacheRead
    }
}

/// Prices by model id, with the date they were read. The built-in table is the only one in the code; `--prices`
/// loads a file over it.
public struct PriceTable: Equatable, Sendable, Codable {
    public var readOn: String
    public var models: [String: ModelPrice]
    public init(readOn: String, models: [String: ModelPrice]) { self.readOn = readOn; self.models = models }

    /// From the Claude API model table, read 2026-12-14. Cache writes are the 5-minute cache's (1.25 times input).
    public static let builtIn = PriceTable(readOn: "2026-12-14", models: [
        "claude-haiku-5-5": ModelPrice(input: 0.10, output: 0.50, cacheWrite: 0.125, cacheRead: 0.01),
        "claude-sonnet-5-5": ModelPrice(input: 2, output: 10, cacheWrite: 2.50, cacheRead: 0.10),
        "claude-opus-5-5": ModelPrice(input: 4, output: 20, cacheWrite: 5, cacheRead: 0.20),
        "claude-fable-5-2": ModelPrice(input: 8, output: 40, cacheWrite: 10, cacheRead: 0.20),
    ])

    /// An override file's models replace or add to `base`'s; its date wins. Throws on bad JSON or a negative price.
    public static func loading(_ data: Data, over base: PriceTable = .builtIn) throws -> PriceTable {
        let file: PriceTable
        do { file = try JSONDecoder().decode(PriceTable.self, from: data) }
        catch { throw ScenarioFileError(message: "price file must be {\"readOn\": \"...\", \"models\": {\"<id>\": {\"input\":…,\"output\":…,\"cacheWrite\":…,\"cacheRead\":…}}}") }
        for (id, p) in file.models where [p.input, p.output, p.cacheWrite, p.cacheRead].contains(where: { !$0.isFinite || $0 < 0 }) {
            throw ScenarioFileError(message: "price for \(ScenarioReport.cell(id)) must be zero or more")
        }
        return PriceTable(readOn: file.readOn, models: base.models.merging(file.models) { _, new in new })
    }

    /// The run's cost in USD; nil for a model not in the table (the local model).
    public func cost(_ t: TokenCount, model: String) -> Double? {
        guard let p = models[model] else { return nil }
        return (Double(t.input) * p.input + Double(t.output) * p.output + Double(t.cacheWrite) * p.cacheWrite
                + Double(t.cacheRead) * p.cacheRead) / 1_000_000
    }
}

/// Mean, population standard deviation, min and max of a list (all 0 for an empty one).
public struct Spread: Equatable, Sendable, Codable {
    public var mean: Double
    public var sd: Double
    public var min: Double
    public var max: Double
    public init(mean: Double, sd: Double, min: Double, max: Double) { self.mean = mean; self.sd = sd; self.min = min; self.max = max }
    public init(_ xs: [Double]) {
        guard !xs.isEmpty else { self.init(mean: 0, sd: 0, min: 0, max: 0); return }
        let mean = xs.reduce(0, +) / Double(xs.count)
        let variance = xs.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(xs.count)
        self.init(mean: mean, sd: variance.squareRoot(), min: xs.min()!, max: xs.max()!)
    }
}

/// The score of one scenario's runs, or of every run.
public struct BenchScore: Equatable, Sendable, Codable {
    public var name: String
    public var runs: Int
    /// Runs that count toward the rates (not stopped, not run, or failed to start).
    public var scored: Int
    public var passes: Int
    public var falseDone: Int
    public var wrongStuck: Int
    /// Passes over scored runs.
    public var successRate: Double
    /// False done over the scored runs that ended done (a stuck or ask scenario's pass claimed nothing); 0 when none did.
    public var falseDoneRate: Double
    public var steps: Spread
    public var seconds: Spread
    /// Mean ms per run, over the runs that measured the phase.
    public var phases: PhaseTimes
    public var meanTokens: TokenCount
    /// Mean USD per scored run; nil when a run's model has no price.
    public var meanCost: Double?
    /// Overall only: the spread of each run number's success rate across the scenarios.
    public var perRun: Spread?

    public init(name: String, runs list: [BenchRun], prices: PriceTable, perRun: Bool = false) {
        let scoredRuns = list.filter(\.scored)
        func count(_ v: ScenarioVerdict) -> Int { scoredRuns.filter { $0.verdict == v }.count }
        self.name = name
        runs = list.count
        scored = scoredRuns.count
        passes = count(.pass)
        falseDone = count(.falseDone)
        wrongStuck = count(.wrongStuck)
        successRate = scored == 0 ? 0 : Double(passes) / Double(scored)
        let doneClaims = scoredRuns.filter { $0.end == .done || $0.verdict == .falseDone }.count
        falseDoneRate = doneClaims == 0 ? 0 : Double(falseDone) / Double(doneClaims)
        steps = Spread(scoredRuns.map { Double($0.steps) })
        seconds = Spread(scoredRuns.map(\.seconds))
        func mean(_ key: KeyPath<PhaseTimes, Int?>) -> Int? {
            let xs = scoredRuns.compactMap { $0.phases[keyPath: key] }
            return xs.isEmpty ? nil : xs.reduce(0, +) / xs.count
        }
        phases = PhaseTimes(observe: mean(\.observe), model: mean(\.model), act: mean(\.act), settle: mean(\.settle))
        let n = max(1, scoredRuns.count)
        let sum = scoredRuns.reduce(TokenCount()) { a, r in
            TokenCount(calls: a.calls.saturatingAdd(r.tokens.calls), input: a.input.saturatingAdd(r.tokens.input),
                       cacheRead: a.cacheRead.saturatingAdd(r.tokens.cacheRead),
                       cacheWrite: a.cacheWrite.saturatingAdd(r.tokens.cacheWrite), output: a.output.saturatingAdd(r.tokens.output))
        }
        meanTokens = TokenCount(calls: sum.calls / n, input: sum.input / n, cacheRead: sum.cacheRead / n,
                                cacheWrite: sum.cacheWrite / n, output: sum.output / n)
        let costs = scoredRuns.map { prices.cost($0.tokens, model: $0.model) }
        meanCost = costs.contains(nil) ? nil : costs.compactMap { $0 }.reduce(0, +) / Double(n)
        if perRun {
            let byRun = Dictionary(grouping: scoredRuns, by: \.run)
            self.perRun = Spread(byRun.keys.sorted().map { k in
                let rs = byRun[k]!
                return Double(rs.filter { $0.verdict == .pass }.count) / Double(rs.count)
            })
        } else {
            self.perRun = nil
        }
    }
}

/// A whole bench: what was measured, each scenario's score, the overall score and every run.
public struct BenchReport: Equatable, Sendable, Codable {
    public static let formatVersion = 1
    public var version: Int
    public var date: String
    /// The loop build under test, as `--loop` named it.
    public var loop: String
    public var model: String
    public var runsPerScenario: Int
    public var pricesReadOn: String
    public var scenarios: [BenchScore]
    public var overall: BenchScore
    public var runs: [BenchRun]

    public init(date: String, loop: String, model: String, runsPerScenario: Int, prices: PriceTable, runs: [BenchRun]) {
        version = Self.formatVersion
        self.date = date; self.loop = loop; self.model = model; self.runsPerScenario = runsPerScenario
        pricesReadOn = prices.readOn
        var order: [String] = []
        for r in runs where !order.contains(r.scenario) { order.append(r.scenario) }
        scenarios = order.map { name in BenchScore(name: name, runs: runs.filter { $0.scenario == name }, prices: prices) }
        overall = BenchScore(name: "overall", runs: runs, prices: prices, perRun: true)
        self.runs = runs
    }

    public func json() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }

    public static func decode(_ data: Data) throws -> BenchReport {
        guard let r = try? JSONDecoder().decode(BenchReport.self, from: data) else {
            throw ScenarioFileError(message: "not a task-bench report")
        }
        guard r.version == formatVersion else { throw ScenarioFileError(message: "report format \(r.version), expected \(formatVersion)") }
        return r
    }

    static func pct(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
    static func ms(_ x: Int?) -> String { x.map { String(format: "%.1f", Double($0) / 1000) } ?? "-" }
    static func usd(_ x: Double?) -> String { x.map { String(format: "$%.4f", $0) } ?? "-" }

    /// One markdown row per scenario and one for all, then a summary line.
    public func table() -> String {
        let head = "| scenario | pass | success | false done | wrong stuck | steps | time s (mean ± sd) | observe s | model s | act s | settle s | tokens in/out | cost |"
        func row(_ s: BenchScore) -> String {
            let inTokens = s.meanTokens.input.saturatingAdd(s.meanTokens.cacheRead).saturatingAdd(s.meanTokens.cacheWrite)
            return "| \(ScenarioReport.cell(s.name)) | \(s.passes)/\(s.scored) | \(Self.pct(s.successRate)) | \(s.falseDone) | \(s.wrongStuck) | "
                + String(format: "%.1f", s.steps.mean) + " | " + String(format: "%.1f ± %.1f", s.seconds.mean, s.seconds.sd) + " | "
                + "\(Self.ms(s.phases.observe)) | \(Self.ms(s.phases.model)) | \(Self.ms(s.phases.act)) | \(Self.ms(s.phases.settle)) | "
                + "\(inTokens)/\(s.meanTokens.output) | \(Self.usd(s.meanCost)) |"
        }
        let rule = "|---|---|---|---|---|---|---|---|---|---|---|---|---|"
        let o = overall
        var lines = [head, rule] + scenarios.map(row) + [row(o)]
        let notYet = runs.filter { $0.verdict == .notRunnable }.count
        let left = o.runs - o.scored - notYet
        var summary = "\(o.passes) of \(o.scored) scored runs pass (\(Self.pct(o.successRate))); false done \(o.falseDone) (\(Self.pct(o.falseDoneRate)) of done claims); wrong stuck \(o.wrongStuck)"
        if let p = o.perRun, runsPerScenario > 1 {
            summary += "; success per run \(Self.pct(p.mean)) ± \(Self.pct(p.sd)) (\(Self.pct(p.min)) to \(Self.pct(p.max)))"
        }
        if left > 0 { summary += "; \(left) not scored (stopped, not run or start failed)" }
        if notYet > 0 { summary += "; \(notYet) not runnable yet (a capability has not shipped)" }
        summary += "; loop \(ScenarioReport.cell(loop)), model \(ScenarioReport.cell(model)), prices read \(ScenarioReport.cell(pricesReadOn))"
        lines += ["", summary]
        return lines.joined(separator: "\n")
    }
}

/// `b` minus `a`, per scenario and overall.
public enum BenchComparison {
    public static func table(a: BenchReport, b: BenchReport) -> String {
        func signed(_ x: Double, _ fmt: String) -> String { (x > 0 ? "+" : "") + String(format: fmt, x) }
        func delta(_ x: BenchScore, _ y: BenchScore) -> String {
            let cost: String
            if let cx = x.meanCost, let cy = y.meanCost { cost = signed(cy - cx, "%.4f") } else { cost = "-" }
            return "\(signed((y.successRate - x.successRate) * 100, "%.0f")) pts | \(signed((y.falseDoneRate - x.falseDoneRate) * 100, "%.0f")) pts | "
                + "\(signed(y.seconds.mean - x.seconds.mean, "%.1f")) | \(signed(y.steps.mean - x.steps.mean, "%.1f")) | \(cost) |"
        }
        var names: [String] = a.scenarios.map(\.name)
        for s in b.scenarios where !names.contains(s.name) { names.append(s.name) }
        var lines = ["a: loop \(ScenarioReport.cell(a.loop)), model \(ScenarioReport.cell(a.model)), \(ScenarioReport.cell(a.date))",
                     "b: loop \(ScenarioReport.cell(b.loop)), model \(ScenarioReport.cell(b.model)), \(ScenarioReport.cell(b.date))", "",
                     "| scenario | success | false done | time s | steps | cost $ |", "|---|---|---|---|---|---|"]
        for name in names {
            let x = a.scenarios.first { $0.name == name }, y = b.scenarios.first { $0.name == name }
            let cell = ScenarioReport.cell(name)
            switch (x, y) {
            case let (x?, y?): lines.append("| \(cell) | " + delta(x, y))
            case (_?, nil): lines.append("| \(cell) | only in a | | | | |")
            default: lines.append("| \(cell) | only in b | | | | |")
            }
        }
        lines.append("| overall | " + delta(a.overall, b.overall))
        return lines.joined(separator: "\n")
    }
}
