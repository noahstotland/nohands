import Testing
import Foundation
@testable import NoHandsCore

@Test func ollamaBodyShape() throws {
    let ctx = IntentContext(frontmostApp: "Finder", mode: .command, labeledElements: [(3, "Back")])
    let data = try OllamaRequestBuilder(model: "qwen2.5:7b-instruct").body(transcript: "go back please", context: ctx)
    let o = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(o["model"] as? String == "qwen2.5:7b-instruct")
    #expect(o["stream"] as? Bool == false)
    #expect(o["keep_alive"] as? String == "30m")
    // A thinking model (Qwen3.5, the 24 GB default) left at its default reasons for seconds first (L1).
    #expect(o["think"] as? Bool == false)
    #expect((o["options"] as? [String: Any])?["temperature"] as? Double == 0)
    // 120 elements plus history is ~4k tokens; Ollama's default 4096 context would silently truncate the system prompt.
    #expect((o["options"] as? [String: Any])?["num_ctx"] as? Int == 8192)
    // The router's request sends the same options as a task step, or Ollama reloads the model between them; a batch
    // of 128 keeps the router's prefix cached on the llama.cpp build (L2).
    let router = try JSONSerialization.jsonObject(with: RouterPrompt.prompt(say: "x", app: "Finder", candidates: []).ollamaBody(model: "m")) as? [String: Any]
    #expect(router?["options"] as? NSDictionary == o["options"] as? NSDictionary)
    #expect((o["options"] as? [String: Any])?["num_batch"] as? Int == 128)
    // The tab kinds are offered only to a request with a Tabs list (a 7B model otherwise answers "close the current tab" with one).
    let request = StepRequest(oneShot: "go back please", context: ctx)
    #expect(o["format"] as? NSDictionary == IntentSchema.orderedSchema(for: request).foundationObject as? NSDictionary)
    #expect(!String(decoding: data, as: UTF8.self).contains("close_tab"))
    var withTabs = request
    withTabs.observation.tabs = TabListing(app: "Chrome", windows: [], hiddenWindows: 0)
    #expect(IntentSchema.orderedSchema(for: withTabs).foundationObject as? NSDictionary == IntentSchema.orderedSchema.foundationObject as? NSDictionary)
    let msgs = try #require(o["messages"] as? [[String: String]])
    #expect(msgs.first == ["role": "system", "content": IntentSchema.systemPrompt + "\n\n" + IntentSchema.localNamedTargetRule])
    #expect(msgs.count == 1 + 2 * IntentExamples.turns.count + 1)
    #expect(msgs.last == ["role": "user", "content": ClaudeRequestBuilder.userMessage(transcript: "go back please", context: ctx)])
}

@Test func examplesAreValidAndCoverKeyCases() throws {
    #expect(IntentExamples.turns.count >= 5)
    for t in IntentExamples.turns {
        #expect(t.user.contains("Request: "))
        let step = try IntentDecoder.step(fromPayloadText: t.assistant)
        #expect(!step.actions.isEmpty || step.status == .ask)
    }
    let users = IntentExamples.turns.map(\.user).joined(separator: "\n")
    for phrase in ["open chrome and go to youtube", "minimize google chrome", "click the back button", "what's the weather"] {
        #expect(users.contains(phrase))
    }
}

@Test func ollamaResponseWithAnInvalidActionRunsNothing() throws {
    let content = #"{"status":"done","actions":[{"kind":"open_app","app_name":"Google Chrome"},{"kind":"fly"}]}"#
    let data = try JSONSerialization.data(withJSONObject: ["message": ["role": "assistant", "content": content], "done": true])
    #expect(throws: IntentDecodeError.rejected(intent: "", reason: #"action 2 ("fly") could not be read"#)) {
        try IntentDecoder.step(fromOllamaResponse: data)
    }
}

@Test func ollamaProseContentIsMalformed() throws {
    let data = try JSONSerialization.data(withJSONObject: ["message": ["role": "assistant", "content": "Sure! Here you go."]])
    #expect(throws: IntentDecodeError.self) { try IntentDecoder.actions(fromOllamaResponse: data) }
    #expect(throws: IntentDecodeError.noTextBlock) { try IntentDecoder.actions(fromOllamaResponse: Data(#"{"done":true}"#.utf8)) }
}

/// The warm-up body shares every message but the last with a real request, so Ollama's prompt cache holds the
/// system prompt and examples (~2,200 tokens, 3-20 s of prefill on an M1 Pro) before the first spoken command.
@Test func ollamaWarmBodyIsAPrefixOfRealRequests() throws {
    let b = OllamaRequestBuilder(model: "qwen2.5:7b-instruct")
    let warm = try #require(try JSONSerialization.jsonObject(with: b.warmBody()) as? [String: Any])
    let ctx = IntentContext(frontmostApp: "Finder", mode: .command, labeledElements: [])
    let real = try #require(try JSONSerialization.jsonObject(with: b.body(transcript: "go back", context: ctx)) as? [String: Any])
    let warmMsgs = try #require(warm["messages"] as? [[String: String]])
    let realMsgs = try #require(real["messages"] as? [[String: String]])
    #expect(warmMsgs.count == realMsgs.count)
    #expect(Array(warmMsgs.dropLast()) == Array(realMsgs.dropLast()))
    #expect(warmMsgs.last?["role"] == "user")
    #expect(warm["model"] as? String == "qwen2.5:7b-instruct")
    #expect(warm["stream"] as? Bool == false)
    #expect(warm["keep_alive"] as? String == "30m")
    let opts = try #require(warm["options"] as? [String: Any])
    #expect(opts["num_predict"] as? Int == 1)
    #expect(opts["num_ctx"] as? Int == 8192)
}

/// `think` must reach Ollama as the value it reads, and nil must leave it out: a model without thinking refuses `true`.
@Test(arguments: [(nil, nil), (OllamaThink.off, false), (.on, true), (.low, "low"), (.high, "high")] as [(OllamaThink?, (any Sendable)?)])
func ollamaBodySendsThinkOnlyWhenAsked(think: OllamaThink?, sent: (any Sendable)?) throws {
    let prompt = RouterPrompt.prompt(say: "tell sam hi", app: "Finder", candidates: [])
    let o = try #require(try JSONSerialization.jsonObject(with: prompt.ollamaBody(model: "m", think: think)) as? [String: Any])
    switch sent {
    case nil: #expect(o["think"] == nil)
    case let b as Bool: #expect(o["think"] as? Bool == b && !(o["think"] is String))
    case let s as String: #expect(o["think"] as? String == s)
    default: Issue.record("unexpected")
    }
}
