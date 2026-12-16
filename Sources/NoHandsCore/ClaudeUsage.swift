import Foundation

/// Token counts from a Messages API response's `usage` block. Numbers only; no response text is read.
public struct ClaudeUsage: Equatable, Sendable {
    /// Input tokens after the last cache breakpoint (not read from or written to the cache).
    public var inputTokens: Int
    public var cacheReadTokens: Int
    public var cacheWriteTokens: Int
    public var outputTokens: Int
    /// The model that served the call, as the response names it (plan H2); nil when it does not. Prices the call.
    public var model: String?
    /// `usage.speed` was `"fast"` (fast mode ran, at its prices).
    public var fast: Bool

    public init(inputTokens: Int, cacheReadTokens: Int, cacheWriteTokens: Int, outputTokens: Int = 0, model: String? = nil,
                fast: Bool = false) {
        self.inputTokens = inputTokens; self.cacheReadTokens = cacheReadTokens; self.cacheWriteTokens = cacheWriteTokens
        self.outputTokens = outputTokens; self.model = model; self.fast = fast
    }

    /// nil when the response is not a JSON object with a `usage` object; a missing count reads as 0.
    public static func from(response data: Data) -> ClaudeUsage? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let usage = root["usage"] as? [String: Any] else { return nil }
        func count(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        return ClaudeUsage(inputTokens: count("input_tokens"), cacheReadTokens: count("cache_read_input_tokens"),
                           cacheWriteTokens: count("cache_creation_input_tokens"), outputTokens: count("output_tokens"),
                           model: root["model"] as? String, fast: usage["speed"] as? String == "fast")
    }

    /// Every token the call counted, of any kind.
    public var allTokens: Int {
        inputTokens.saturatingAdd(cacheReadTokens).saturatingAdd(cacheWriteTokens).saturatingAdd(outputTokens)
    }

    /// The call's estimated cost from `ClaudeModels`; nil for a model with no price row (never a guessed price).
    public var dollars: Double? { model.flatMap(ClaudeModels.info).map { $0.dollars(self, fast: fast) } }

    /// `cache=<read>/<written> in=<uncached input> out=<output>`, or `cache=-` without usage. Counts only.
    public static func logFragment(_ usage: ClaudeUsage?) -> String {
        guard let u = usage else { return "cache=-" }
        return "cache=\(u.cacheReadTokens)/\(u.cacheWriteTokens) in=\(u.inputTokens) out=\(u.outputTokens)"
    }
}

extension Int {
    /// `self + other`, clamped to `Int.max` or `Int.min` instead of trapping on overflow.
    func saturatingAdd(_ other: Int) -> Int {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? (other > 0 ? .max : .min) : sum
    }
}

/// Running sum of the Claude calls made in one app session. Counts only; no text ever reaches it.
public struct ClaudeUsageTotal: Codable, Equatable, Sendable {
    public private(set) var calls = 0
    public private(set) var input = 0
    public private(set) var cacheRead = 0
    public private(set) var cacheWrite = 0
    public private(set) var output = 0
    /// Estimated dollars of the calls whose model has a price (plan H2).
    public private(set) var dollars: Double = 0
    /// Tokens of the calls whose model has no price: shown as tokens, never priced.
    public private(set) var unpricedTokens = 0

    public init() {}

    /// Adds one call. A call with no `usage` object (nil) still counts as a call, with zero tokens.
    public func adding(_ usage: ClaudeUsage?) -> ClaudeUsageTotal {
        var t = self
        t.calls = t.calls.saturatingAdd(1)
        if let u = usage {
            t.input = t.input.saturatingAdd(u.inputTokens); t.cacheRead = t.cacheRead.saturatingAdd(u.cacheReadTokens)
            t.cacheWrite = t.cacheWrite.saturatingAdd(u.cacheWriteTokens); t.output = t.output.saturatingAdd(u.outputTokens)
            if let d = u.dollars { t.dollars += d } else { t.unpricedTokens = t.unpricedTokens.saturatingAdd(u.allTokens) }
        }
        return t
    }

    /// `Claude this session: 14 calls, 31k in, 9k cached, 2k out`; nil before the first call.
    /// "in" is uncached input plus cache writes (both billed as fresh input); "cached" is cache reads.
    public var menuLine: String? {
        guard calls > 0 else { return nil }
        return "Claude this session: \(calls) \(calls == 1 ? "call" : "calls"), \(Self.short(input.saturatingAdd(cacheWrite))) in, "
            + "\(Self.short(cacheRead)) cached, \(Self.short(output)) out"
    }

    /// `calls=<n> in=<uncached> cache=<read>/<written> out=<output>`. Numbers only.
    public var logFragment: String {
        "calls=\(calls) in=\(input) cache=\(cacheRead)/\(cacheWrite) out=\(output)"
    }

    /// Under 1,000 as is; 1,000 to 9,999 as `1.2k` (`.0` dropped); up to a million as whole `k`; then `1.2M`.
    /// Rounds down, so a figure never reads higher than it is (and 9,999 is not `10.0k`).
    public static func short(_ n: Int) -> String {
        func tenths(_ n: Int, per unit: Int) -> String {
            let t = n / (unit / 10)
            return t % 10 == 0 ? "\(t / 10)" : "\(t / 10).\(t % 10)"
        }
        switch n {
        case ..<1_000: return "\(n)"
        case ..<10_000: return tenths(n, per: 1_000) + "k"
        case ..<1_000_000: return "\(n / 1_000)k"
        default: return tenths(n, per: 1_000_000) + "M"
        }
    }
}

/// What the menu says Claude cost (plan H2), from the meter's sums. Dollars are estimates from `ClaudeModels`;
/// a model with no price shows tokens only.
public enum ClaudeCostText {
    /// `Claude cost: last task ~$0.12 · today ~$1.40`; nil before today's first call.
    public static func menuLine(task: ClaudeUsageTotal, today: ClaudeUsageTotal) -> String? {
        guard today.calls > 0 else { return nil }
        let last = task.calls > 0 ? "last task \(amount(task)) · " : ""
        return "Claude cost: " + last + "today \(amount(today))"
    }

    /// `~$1.40`, `~$1.40 + 12k tokens unpriced`, or `12k tokens` when nothing had a price.
    static func amount(_ t: ClaudeUsageTotal) -> String {
        let tokens = "\(ClaudeUsageTotal.short(t.unpricedTokens)) tokens"
        let priced = t.calls > 0 && (t.dollars > 0 || t.unpricedTokens == 0)
        guard priced else { return tokens }
        return dollars(t.dollars) + (t.unpricedTokens > 0 ? " + \(tokens) unpriced" : "")
    }

    /// `~$0.42`; under a cent `<$0.01`; zero `$0.00`.
    public static func dollars(_ d: Double) -> String {
        if d <= 0 { return "$0.00" }
        if d < 0.01 { return "<$0.01" }
        return "~$" + String(format: "%.2f", (d * 100).rounded(.down) / 100)
    }
}

/// Today's Claude spend (plan H2): the local date it belongs to and the counts. Persisted as counts only.
public struct DailyUsage: Codable, Equatable, Sendable {
    public var day: String
    public var total: ClaudeUsageTotal

    public init(day: String, total: ClaudeUsageTotal = ClaudeUsageTotal()) { self.day = day; self.total = total }

    /// The local calendar day of `date`, `yyyy-MM-dd`: the total resets at local midnight.
    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The stored day if it is `day`, else a fresh one. Bytes that do not decode (a corrupt file) read as zero.
    public static func read(_ data: Data?, day: String) -> DailyUsage {
        guard let data, let stored = try? JSONDecoder().decode(DailyUsage.self, from: data), stored.day == day else {
            return DailyUsage(day: day)
        }
        return stored
    }

    public var encoded: Data { (try? JSONEncoder().encode(self)) ?? Data() }
}

/// The optional daily cap (plan H2, `claudeDailyCapUSD`).
public enum ClaudeDailyCap {
    /// The line a Claude task ends with, or nil while today is under the cap (or there is none).
    public static func line(today: ClaudeUsageTotal, capUSD: Double?) -> String? {
        guard let cap = capUSD, today.dollars >= cap else { return nil }
        return "Claude stopped: today's cap of $\(String(format: "%.2f", cap)) is spent; raise claudeDailyCapUSD or wait for midnight"
    }
}
