import Foundation

/// Dollars per million tokens for one kind of token. `cacheWrite` is the 5-minute write, the only one NoHands asks for
/// (`cache_control: ephemeral`).
public struct ClaudePrice: Equatable, Sendable {
    public var input: Double
    public var cacheWrite: Double
    public var cacheRead: Double
    public var output: Double

    public init(input: Double, cacheWrite: Double, cacheRead: Double, output: Double) {
        self.input = input; self.cacheWrite = cacheWrite; self.cacheRead = cacheRead; self.output = output
    }

    /// Dollars for one call's tokens at these prices.
    public func dollars(_ u: ClaudeUsage) -> Double {
        (Double(u.inputTokens) * input + Double(u.cacheWriteTokens) * cacheWrite + Double(u.cacheReadTokens) * cacheRead
            + Double(u.outputTokens) * output) / 1_000_000
    }
}

/// What NoHands knows about one Claude model: its prices and whether it has fast mode.
public struct ClaudeModelInfo: Equatable, Sendable {
    public var id: String
    public var standard: ClaudePrice
    /// A request whose prompt (input, cache writes and cache reads together) is over `longPromptOver` tokens pays
    /// `longPrompt` for all its tokens (Claude Haiku 5.5).
    public var longPromptOver: Int?
    public var longPrompt: ClaudePrice?
    /// Fast mode's prices (`speed: "fast"`); nil when the model has no fast mode.
    public var fast: ClaudePrice?

    public var hasFastMode: Bool { fast != nil }

    /// The prices one call paid.
    public func price(for u: ClaudeUsage, fast ranFast: Bool) -> ClaudePrice {
        if ranFast, let fast { return fast }
        let prompt = u.inputTokens.saturatingAdd(u.cacheWriteTokens).saturatingAdd(u.cacheReadTokens)
        if let over = longPromptOver, let longPrompt, prompt > over { return longPrompt }
        return standard
    }

    public func dollars(_ u: ClaudeUsage, fast: Bool) -> Double { price(for: u, fast: fast).dollars(u) }
}

/// The one price table (plan A3, H2). Read from <https://platform.claude.com/docs/en/about-claude/pricing> on
/// `pricesRead`; Anthropic's bill is the truth, these are estimates.
public enum ClaudeModels {
    public static let pricesRead = "2026-12-16"
    public static let agentDefault = "claude-opus-5-5"

    public static let all: [ClaudeModelInfo] = [
        ClaudeModelInfo(id: "claude-opus-5-5",
                        standard: ClaudePrice(input: 4, cacheWrite: 5, cacheRead: 0.20, output: 20),
                        // Fast mode is $8 / $40; the cache multipliers (1.25 write, 0.05 read) apply on top.
                        fast: ClaudePrice(input: 8, cacheWrite: 10, cacheRead: 0.40, output: 40)),
        ClaudeModelInfo(id: "claude-sonnet-5-5",
                        standard: ClaudePrice(input: 2, cacheWrite: 2.50, cacheRead: 0.10, output: 10)),
        ClaudeModelInfo(id: "claude-haiku-5-5",
                        standard: ClaudePrice(input: 0.10, cacheWrite: 0.125, cacheRead: 0.01, output: 0.50),
                        longPromptOver: 100_000,
                        longPrompt: ClaudePrice(input: 0.50, cacheWrite: 0.625, cacheRead: 0.05, output: 2.50)),
    ]

    public static func info(_ id: String) -> ClaudeModelInfo? { all.first { $0.id == id } }

    /// One call in input-equivalent tokens: each token weighed by its price over the model's standard input price, so
    /// a cache read on Claude Opus 5.5 counts 0.05, a cache write 1.25, an output token 5, and fast mode doubles them.
    /// A model with no price row is weighed with the common ratios (read 0.1, write 1.25, output 5).
    public static func weightedTokens(_ u: ClaudeUsage, model: String, fast: Bool) -> Double {
        guard let info = info(model) else { return unpriced.dollars(u) * 1_000_000 }
        return info.dollars(u, fast: fast) / info.standard.input * 1_000_000
    }

    /// Ratios only (input at 1), for a model with no price row.
    static let unpriced = ClaudePrice(input: 1, cacheWrite: 1.25, cacheRead: 0.1, output: 5)
}

