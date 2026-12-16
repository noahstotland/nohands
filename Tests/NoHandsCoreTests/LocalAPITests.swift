import Testing
import Foundation
@testable import NoHandsCore

@Test func localAPIParsesAndFallsBackToOllama() throws {
    let cases: [(String, LocalAPI)] = [
        ("{}", .ollama), (#"{"localAPI":"openai"}"#, .openai), (#"{"localAPI":"ollama"}"#, .ollama),
        (#"{"localAPI":"lmstudio"}"#, .ollama), (#"{"localAPI":3}"#, .ollama),
    ]
    for (json, want) in cases {
        #expect(try AppConfig.load(from: Data(json.utf8), environment: [:]).localAPI == want, "\(json)")
    }
    let models = LocalAPI.openai.modelNames(from: Data(#"{"data":[{"id":"qwen/qwen3-8b"},{"id":"gemma"}]}"#.utf8))
    #expect(LocalAPI.openai.lists("qwen/qwen3-8b", in: models) && !LocalAPI.openai.lists("gemma:latest", in: models))
}

@Test func openAIBodyCarriesTheSchemaAndReadsChoicesContent() throws {
    let prompt = ModelPrompt(system: "sys", examples: [(user: "u1", assistant: "a1")], user: "go",
                             schema: RewriteRequestBuilder.schema, maxTokens: 300)
    let data = prompt.localBody(.openai, model: "m", stream: true)
    let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(body["model"] as? String == "m" && body["stream"] as? Bool == true && body["max_tokens"] == nil)
    #expect(body["temperature"] as? Int == 0 && body["reasoning_effort"] as? String == "none")
    #expect(body["format"] == nil && body["options"] == nil && body["keep_alive"] == nil && body["think"] == nil)
    let format = try #require(body["response_format"] as? [String: Any])
    let schema = try #require(format["json_schema"] as? [String: Any])
    #expect(format["type"] as? String == "json_schema" && schema["strict"] as? Bool == true)
    #expect(String(decoding: data, as: UTF8.self).contains(String(decoding: RewriteRequestBuilder.schema.data, as: UTF8.self)))
    #expect((body["messages"] as? [[String: String]])?.map { $0["role"] ?? "" } == ["system", "user", "assistant", "user"])

    let reply = #"{"choices":[{"index":0,"message":{"role":"assistant","content":"{\"text\":\"hi\"}"}}]}"#
    #expect(try ModelPrompt.payload(from: .openai, Data(reply.utf8)) == #"{"text":"hi"}"#)
    #expect(try RewriteResult.decode(from: .openai, Data(reply.utf8)) == "hi")
    for bad in [#"{"choices":[]}"#, #"{"message":{"content":"x"}}"#, #"{"choices":[{"message":{"content":null}}]}"#, "nope"] {
        #expect(throws: ModelAnswerError.noAnswer, "\(bad)") { try ModelPrompt.payload(from: .openai, Data(bad.utf8)) }
    }
}

@Test func streamLinesReadAsEachAPISendsThem() {
    typealias P = LocalAPI.StreamPiece
    let cases: [(LocalAPI, String, P?)] = [
        (.openai, #"data: {"choices":[{"delta":{"content":"Hel"}}]}"#, P(text: "Hel")),
        (.openai, #"data:{"choices":[{"delta":{"role":"assistant"}}]}"#, P()),
        (.openai, "data: [DONE]", P(done: true)),
        (.openai, #"data: {"error":{"message":"model not found"}}"#, P(error: "model not found")),
        (.openai, ": keep-alive", nil), (.openai, "", nil), (.openai, "event: message", nil),
        (.openai, #"{"choices":[{"delta":{"content":"x"}}]}"#, nil),
        (.ollama, #"{"message":{"content":"Hel"},"done":false}"#, P(text: "Hel")),
        (.ollama, #"{"message":{"content":""},"done":true}"#, P(done: true)),
        (.ollama, #"{"error":"boom"}"#, P(error: "boom")),
        (.ollama, "", nil),
    ]
    for (api, line, want) in cases { #expect(api.streamPiece(line) == want, "\(api) \(line)") }
}
