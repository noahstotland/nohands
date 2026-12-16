import Testing
import Foundation
@testable import NoHandsCore

@Test func callsArePricedByTheModelThatRanAndAnUnknownModelShowsTokensOnly() {
    let opus = ClaudeUsage(inputTokens: 1_000, cacheReadTokens: 100_000, cacheWriteTokens: 4_000, outputTokens: 700, model: "claude-opus-5-5")
    var fast = opus; fast.fast = true
    var other = opus; other.model = "claude-opus-9"
    var unnamed = opus; unnamed.model = nil
    // opus: 1,000 × $4 + 100,000 × $0.20 + 4,000 × $5 + 700 × $20, per million = $0.058
    // (calls, menu amount)
    let table: [([ClaudeUsage?], String)] = [
        ([opus], "~$0.05"),
        ([opus, fast], "~$0.17"),                      // fast mode doubles: 0.058 + 0.116
        ([other], "105k tokens"),                       // no price row: tokens only
        ([unnamed, nil], "105k tokens"),
        ([opus, other], "~$0.05 + 105k tokens unpriced"),
        ([ClaudeUsage(inputTokens: 10, cacheReadTokens: 0, cacheWriteTokens: 0, model: "claude-haiku-5-5")], "<$0.01"),
    ]
    for (calls, amount) in table {
        let total = calls.reduce(ClaudeUsageTotal()) { $0.adding($1) }
        #expect(ClaudeCostText.menuLine(task: total, today: total) == "Claude cost: last task \(amount) · today \(amount)", "\(amount)")
    }
    let today = ClaudeUsageTotal().adding(opus)
    #expect(ClaudeCostText.menuLine(task: ClaudeUsageTotal(), today: today) == "Claude cost: today ~$0.05")
    #expect(ClaudeCostText.menuLine(task: ClaudeUsageTotal(), today: ClaudeUsageTotal()) == nil)

    // The model and speed come from the response, and from a stream's message_start and usage.
    let response = #"{"model":"claude-opus-5-5","usage":{"input_tokens":7,"speed":"fast"}}"#
    #expect(ClaudeUsage.from(response: Data(response.utf8)) == ClaudeUsage(inputTokens: 7, cacheReadTokens: 0, cacheWriteTokens: 0,
                                                                            model: "claude-opus-5-5", fast: true))
    var stream = ConversationStream()
    var end: TurnEnd?
    for line in [#"data: {"type":"message_start","message":{"model":"claude-sonnet-5-5","usage":{"input_tokens":5}}}"#,
                 #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":3}}"#,
                 #"data: {"type":"message_stop"}"#] {
        for case .end(let e) in stream.feed(line) { end = e }
    }
    #expect(end?.usage == ClaudeUsage(inputTokens: 5, cacheReadTokens: 0, cacheWriteTokens: 0, outputTokens: 3, model: "claude-sonnet-5-5"))
}

@Test func todaysCountsResetAtLocalMidnightHoldCountsOnlyAndACorruptFileIsZero() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let late = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 23, minute: 59)))
    let day = DailyUsage.dayKey(late, calendar: calendar)
    #expect(day == "2026-12-16" && DailyUsage.dayKey(late.addingTimeInterval(120), calendar: calendar) == "2026-12-17")

    let used = ClaudeUsageTotal().adding(ClaudeUsage(inputTokens: 9, cacheReadTokens: 0, cacheWriteTokens: 0, model: "claude-opus-5-5"))
    let stored = DailyUsage(day: day, total: used).encoded
    // (bytes, day asked, calls read back)
    let table: [(Data?, String, Int)] = [
        (stored, day, 1),
        (stored, "2026-12-17", 0),                 // past midnight
        (Data("{not json".utf8), day, 0),
        (Data(#"{"day":"2026-12-16","total":{"calls":"x"}}"#.utf8), day, 0),
        (nil, day, 0),
    ]
    for (i, (data, asked, calls)) in table.enumerated() {
        #expect(DailyUsage.read(data, day: asked).total.calls == calls, "row \(i)")
    }
    let keys = try #require(try JSONSerialization.jsonObject(with: stored) as? [String: Any])
    #expect(Set(keys.keys) == ["day", "total"])
    #expect(Set((keys["total"] as? [String: Any] ?? [:]).keys)
            == ["calls", "input", "cacheRead", "cacheWrite", "output", "dollars", "unpricedTokens"])
}

@Test func theDailyCapIsOffByDefaultAndMovesAutoToTheLocalModelWhenSpent() throws {
    // (config.json, cap read)
    let table: [(String, Double?)] = [
        ("{}", nil), (#"{"claudeDailyCapUSD":5}"#, 5), (#"{"claudeDailyCapUSD":0}"#, nil),
        (#"{"claudeDailyCapUSD":-2}"#, nil), (#"{"claudeDailyCapUSD":"lots"}"#, nil),
    ]
    for (json, cap) in table {
        #expect(try AppConfig.load(from: Data(json.utf8), environment: [:]).claudeDailyCapUSD == cap, "\(json)")
    }
    let spent = ClaudeUsageTotal().adding(ClaudeUsage(inputTokens: 1_000_000, cacheReadTokens: 0, cacheWriteTokens: 0, model: "claude-opus-5-5"))
    #expect(ClaudeDailyCap.line(today: spent, capUSD: 4) != nil && ClaudeDailyCap.line(today: spent, capUSD: 4.01) == nil)
    #expect(ClaudeDailyCap.line(today: spent, capUSD: nil) == nil)

    // (intentBackend, capped, backend in effect)
    let backends: [(IntentBackend, Bool, EffectiveBackend)] = [
        // `auto` is local first (plan L6; its hand-off checks the cap); `claudeFirst` is what `auto` was.
        (.claudeFirst, false, .claude), (.claudeFirst, true, .local), (.auto, false, .local), (.claude, true, .claude), (.local, true, .local),
    ]
    for (choice, capped, effective) in backends {
        var c = AppConfig()
        c.anthropicAPIKey = "k"; c.intentBackend = choice; c.claudeCapped = capped
        #expect(c.effectiveBackend == effective, "\(choice) \(capped)")
    }
}
