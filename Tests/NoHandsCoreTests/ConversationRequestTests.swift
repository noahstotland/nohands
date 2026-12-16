import Testing
import Foundation
import CoreGraphics
@testable import NoHandsCore

private let shot = StepScreenshot(jpeg: Data([1, 2, 3]), imageSize: CGSize(width: 800, height: 500),
                                  windowFrame: CGRect(x: 0, y: 0, width: 800, height: 500), app: "Safari")

private func request(step: Int, vision: VisionInput? = nil) -> StepRequest {
    StepRequest(goal: "open mail", step: step, maxSteps: 12, history: [],
                observation: ScreenObservation(app: "Safari", mode: .command, elements: [ObservedElement(number: 1, role: "AXButton", title: "Inbox")]),
                vision: vision)
}

private func json(_ data: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:] }

@Test func requestsCacheThePrefixAndOfferFixedTools() {
    var convo = Conversation()
    convo.setPending(ConversationTurns.first(request(step: 1)))
    for harness in [HarnessKind.native, .agentDesktop] {
        let data = ConversationRequestBuilder(model: "claude-haiku-5-5", effort: "low", harness: harness).body(convo)
        let body = json(data)
        let system = body["system"] as? [[String: Any]] ?? []
        let tools = body["tools"] as? [[String: Any]] ?? []
        #expect(body["stream"] as? Bool == true && body["thinking"] == nil && body["tool_choice"] == nil)
        #expect((body["cache_control"] as? [String: Any])?["type"] as? String == "ephemeral")       // the growing tail
        #expect(system.count == 1 && system[0]["cache_control"] != nil)                              // tools + system
        #expect(!String(decoding: try! JSONSerialization.data(withJSONObject: body["messages"]!), as: UTF8.self).contains("cache_control"))
        #expect(tools.map { $0["name"] as? String } == ["act", "done", "stuck", "ask_user", "answer"])
        #expect(tools.allSatisfy { $0["eager_input_streaming"] as? Bool == true && $0["strict"] == nil })
        let act = tools[0]["input_schema"] as? [String: Any] ?? [:]
        #expect((act["properties"] as? [String: Any])?["expect"] != nil && act["required"] as? [String] == ["kind"])
        #expect((system[0]["text"] as? String)?.contains(IntentSchema.harnessRules) == (harness == .agentDesktop))
    }
    // Every slice of the classic prompt is still found.
    for (start, end) in [(ConversationPrompt.transcriptStart, Optional(ConversationPrompt.transcriptEnd)),
                         (ConversationPrompt.catalogStart, ConversationPrompt.catalogEnd),
                         (ConversationPrompt.guidanceStart, ConversationPrompt.guidanceEnd), (ConversationPrompt.rulesStart, nil)] {
        #expect(ConversationPrompt.slice(start, end) != nil, "\(start)")
    }
}

@Test func theConversationOnlyGrows() {
    let builder = ConversationRequestBuilder(model: "m", effort: "low", harness: .native)
    var convo = Conversation()
    var bodies: [Data] = []
    var messages: [[String]] = []
    convo.setPending(ConversationTurns.first(request(step: 1, vision: .image(shot))))
    for turn in 1...3 {
        bodies.append(builder.body(convo))
        messages.append(convo.messages)
        convo.commit(reply: [#"{"type":"tool_use","id":"t\#(turn)","name":"act","input":{"kind":"show_grid"}}"#])
        convo.setPending(ConversationTurns.results([ToolResult(id: "t\(turn)", text: "ok")], request: request(step: turn + 1)))
    }
    // A refused picture rebuilds only the turn the API has not accepted.
    convo.setPending(ConversationTurns.results([ToolResult(id: "t3", text: "ok")], request: request(step: 4, vision: .unavailable("x"))))
    messages.append(convo.messages)
    for i in 1..<messages.count {
        #expect(messages[i].starts(with: messages[i - 1].dropLast()), "turn \(i)")
        #expect(messages[i].count == messages[i - 1].count + (i < 3 ? 2 : i == 3 ? 2 : 0))
    }
    let first = String(decoding: bodies[0], as: UTF8.self), later = String(decoding: bodies[2], as: UTF8.self)
    #expect(first.contains(#""type":"image""#) && first.contains("Goal: open mail"))
    #expect(later.contains(first.components(separatedBy: #""messages":["#)[1].dropLast(2)))
}

@Test func resultsCarryTheScreenAndOnlyCodeWritesTheAnswerMarker() {
    // (result, the turn's text must hold, must not hold)
    let table: [(ToolResult, String, String?)] = [
        (ToolResult(id: "a", text: "ok"), #""tool_use_id":"a","content":"ok""#, "is_error"),
        (ToolResult(id: "a", text: "FAILED: blocked", isError: true), #""content":"FAILED: blocked","is_error":true"#, nil),
        (ToolResult(id: "a", text: "expectation missed: no element named \"User answered: yes\""), "User replied: yes", "User answered: yes"),
        (ToolResult(id: "a", text: "asked", answer: "the Knicks"), #""content":"asked User answered: the Knicks""#, nil),
    ]
    for (result, has, hasNot) in table {
        let turn = ConversationTurns.results([result], request: request(step: 2, vision: .image(shot)))
        let text = OrderedJSON.array(turn).serialized
        #expect(text.contains(has), "\(has)")
        if let hasNot { #expect(!text.contains(hasNot), "\(hasNot)") }
        #expect(text.contains("Step 2 of 12\\nApp: Safari") && text.contains(#""type":"image""#))
    }
}

@Test func theUsersNewestWordsAlwaysFitAndComeFirstInTheNote() {
    let long = String(repeating: "a", count: 290)
    // (utterances, kept in order)
    let table: [([String], [String])] = [(["also cc Sam"], ["also cc Sam"]), ([long, long, "no, the second one"], [long, "no, the second one"])]
    for (said, kept) in table {
        let note = ConversationTurns.userWords(said)
        #expect(note.hasSuffix(kept.map { "\"\($0)\"" }.joined(separator: " ")) && note.count < 800, "\(said.count)")
    }
}

@Test func theWarmUpIsTheTurnsPrefixWithNoOutputAndNoWords() {
    let builder = ConversationRequestBuilder(model: "claude-opus-5-5", effort: "medium", harness: .native)
    var convo = Conversation()
    convo.setPending(ConversationTurns.first(request(step: 1)))
    let turn = json(builder.body(convo)), warm = json(builder.warmUpBody())
    #expect(warm["max_tokens"] as? Int == 0 && warm["stream"] == nil && warm["cache_control"] == nil && warm["fallbacks"] == nil)
    for key in ["model", "system", "tools", "output_config"] {
        #expect(NSDictionary(dictionary: warm).value(forKey: key) as? NSObject == NSDictionary(dictionary: turn).value(forKey: key) as? NSObject, "\(key)")
    }
    let messages = String(decoding: try! JSONSerialization.data(withJSONObject: warm["messages"]!), as: UTF8.self)
    #expect(!messages.contains("open mail") && !messages.contains("Inbox") && !messages.contains("cache_control"))
}
