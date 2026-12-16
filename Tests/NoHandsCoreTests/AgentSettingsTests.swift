import Testing
import Foundation
@testable import NoHandsCore

@Test func agentKeysDefaultClampAndFallBackWithOneLine() throws {
    // (config.json, model, effort, fast, steps, cap, lines naming)
    let table: [(String?, String, String, Bool, Int, Int, [String])] = [
        (nil, "claude-opus-5-5", "low", false, 40, 500_000, []),
        (#"{"agentModel":"claude-sonnet-5-5","agentEffort":"high","maxAgentSteps":12,"agentTaskTokenCap":90000}"#,
         "claude-sonnet-5-5", "high", false, 12, 90_000, []),
        (#"{"agentModel":"gpt-9","agentEffort":"turbo"}"#, "claude-opus-5-5", "low", false, 40, 500_000, ["agentModel", "agentEffort"]),
        (#"{"agentFastMode":true}"#, "claude-opus-5-5", "low", true, 40, 500_000, []),
        (#"{"agentModel":"claude-haiku-5-5","agentFastMode":true}"#, "claude-haiku-5-5", "low", false, 40, 500_000, ["agentFastMode"]),
        (#"{"agentModel":"claude-sonnet-5-5","agentFastMode":true}"#, "claude-sonnet-5-5", "low", false, 40, 500_000, ["agentFastMode"]),
        (#"{"agentModel":"nope","agentFastMode":true}"#, "claude-opus-5-5", "low", true, 40, 500_000, ["agentModel"]),
        (#"{"maxAgentSteps":0,"agentTaskTokenCap":0}"#, "claude-opus-5-5", "low", false, 1, 500_000, ["agentTaskTokenCap"]),
        (#"{"maxAgentSteps":5000,"agentTaskTokenCap":-3}"#, "claude-opus-5-5", "low", false, 100, 500_000, ["agentTaskTokenCap"]),
        (#"{"agentTaskTokenCap":5}"#, "claude-opus-5-5", "low", false, 40, 20_000, []),
        (#"{"agentTaskTokenCap":999999999999}"#, "claude-opus-5-5", "low", false, 40, 20_000_000, []),
        (#"{"agentModel":7,"agentFastMode":"yes","maxAgentSteps":"many"}"#, "claude-opus-5-5", "low", false, 40, 500_000, []),
    ]
    for (json, model, effort, fast, steps, cap, lines) in table {
        let c = try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:])
        let s = c.agentSettings
        #expect(s == AgentSettings(model: model, effort: effort, fastMode: fast, maxSteps: steps, taskTokenCap: cap), "\(json ?? "nil")")
        #expect(c.agentNotes.count == lines.count && zip(c.agentNotes, lines).allSatisfy { $0.hasPrefix($1) }, "\(json ?? "nil"): \(c.agentNotes)")
        // The classic loop's keys never move.
        #expect(c.intentModel == "claude-haiku-5-5" && c.intentEffort == "low" && c.maxTaskSteps == 12, "\(json ?? "nil")")
    }
}

@Test func everyAgentRequestSendsEffortAndSpeedOnlyWhereFastModeExists() throws {
    for info in ClaudeModels.all {
        for effort in AppConfig.efforts {
            for fast in [false, true] {
                let json = #"{"agentModel":"\#(info.id)","agentEffort":"\#(effort)","agentFastMode":\#(fast)}"#
                let settings = try AppConfig.load(from: Data(json.utf8), environment: [:]).agentSettings
                let builder = ConversationRequestBuilder(agent: settings, harness: .native)
                var convo = Conversation()
                convo.setPending([.object([("type", .string("text")), ("text", .string("hi"))])])
                for body in [builder.body(convo), builder.warmUpBody()] {
                    let root = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
                    #expect(root["model"] as? String == info.id)
                    #expect((root["output_config"] as? [String: Any])?["effort"] as? String == effort, "\(json)")
                    #expect(root["speed"] as? String == (fast && info.hasFastMode ? "fast" : nil), "\(json)")
                }
            }
        }
    }
    // The classic loop's builder sends no speed.
    let classic = ConversationRequestBuilder(model: "claude-haiku-5-5", effort: "low", harness: .native).body(Conversation())
    #expect(!String(decoding: classic, as: UTF8.self).contains("speed"))
}

@Test func taskSpendWeighsTokensByPriceAndReachesTheCap() {
    let u = ClaudeUsage(inputTokens: 1_000, cacheReadTokens: 100_000, cacheWriteTokens: 4_000, outputTokens: 700)
    // (model, fast, input-equivalent tokens for `u`)
    let table: [(String, Bool, Double)] = [
        ("claude-opus-5-5", false, 1_000 + 100_000 * 0.05 + 4_000 * 1.25 + 700 * 5),   // 14,500
        ("claude-opus-5-5", true, 2 * 14_500),
        ("claude-sonnet-5-5", false, 14_500),
        ("claude-haiku-5-5", false, 1_000 + 100_000 * 0.1 + 4_000 * 1.25 + 700 * 5),   // prompt 105,000: long-prompt prices
        ("unknown-model", false, 1_000 + 100_000 * 0.1 + 4_000 * 1.25 + 700 * 5),
    ]
    for (model, fast, expected) in table {
        let weighed = ClaudeModels.weightedTokens(u, model: model, fast: fast)
        let longPrompt = model == "claude-haiku-5-5" ? 5.0 : 1.0
        #expect(abs(weighed - expected * longPrompt) < 0.01, "\(model) fast \(fast): \(weighed)")
    }
    var spend = TaskSpend(cap: 29_000, model: "claude-opus-5-5", fast: false)
    spend.add(u); spend.add(nil)
    #expect(!spend.reached)
    spend.add(u)
    #expect(spend.reached && spend.stopLine.contains("agentTaskTokenCap"))
}
