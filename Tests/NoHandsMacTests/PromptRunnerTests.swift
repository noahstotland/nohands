import Testing
import Foundation
import os
import NoHandsCore
@testable import NoHandsMac

// Extends the Claude suite (serialized) so every test shares StubProtocol's static state without racing.
extension ClaudeIntentResolverTests {
    @Test func promptRunnersSendTheRouterCallToTheirBackendAndReturnTheAnswer() async throws {
        var config = AppConfig()
        config.anthropicAPIKey = "sk-test-key"
        let prompt = RouterPrompt.prompt(say: "tell sam hi", app: "Finder", candidates: [])
        let answer = #"{"route":"ignore"}"#

        StubProtocol.reset { _ in (200, try! JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": answer]]])) }
        #expect(try await ClaudePromptRunner(config: config, session: makeSession(), meter: ClaudeUsageMeter()).run(prompt) == answer)
        let sent = try #require(StubProtocol.requests.first)
        #expect(sent.url == ClaudeIntentResolver.endpoint && sent.value(forHTTPHeaderField: "x-api-key") == "sk-test-key")
        let body = try #require(JSONSerialization.jsonObject(with: StubProtocol.bodies[0]) as? [String: Any])
        let format = (body["output_config"] as? [String: Any])?["format"] as? [String: Any]
        #expect(format?["type"] as? String == "json_schema" && body["model"] as? String == config.intentModel)
        #expect((body["messages"] as? [Any])?.count == 2 * RouterPrompt.examples.count + 1)

        StubProtocol.reset { _ in (200, try! JSONSerialization.data(withJSONObject: ["message": ["content": answer]])) }
        #expect(try await OllamaPromptRunner(config: config, session: makeSession()).run(prompt) == answer)
        #expect(StubProtocol.requests.first?.url?.absoluteString == "http://127.0.0.1:11434/api/chat")
        var openai = config; openai.localAPI = .openai
        StubProtocol.reset { _ in (200, try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": answer]]]])) }
        #expect(try await OllamaPromptRunner(config: openai, session: makeSession()).run(prompt) == answer)
        #expect(StubProtocol.requests.first?.url?.absoluteString == "http://127.0.0.1:11434/v1/chat/completions")

        // A refusal or a missing key is an error, never an answer.
        StubProtocol.reset { _ in (200, try! JSONSerialization.data(withJSONObject: ["stop_reason": "refusal", "content": []])) }
        await #expect(throws: ModelAnswerError.refused) {
            try await ClaudePromptRunner(config: config, session: makeSession(), meter: ClaudeUsageMeter()).run(prompt)
        }
        var noKey = config; noKey.anthropicAPIKey = nil
        await #expect(throws: IntentError.self) { try await ClaudePromptRunner(config: noKey, session: makeSession()).run(prompt) }
    }
}

extension ClaudeIntentResolverTests {
    /// The local backend's writer reaches loopback Ollama only (L3): with a Claude key set and an `ollamaURL` that
    /// names another host, every request still goes to 127.0.0.1, and the streamed answer arrives piece by piece.
    @Test func theLocalWriterStreamsFromLoopbackOnlyEvenWithAKeyAndAForeignURL() async throws {
        var config = AppConfig()
        config.intentBackend = .local
        config.anthropicAPIKey = "sk-test-key"
        config.ollamaURL = "http://example.com:11434"
        let lines = [#"{"message":{"content":"{\"text\": \"I'm disa"},"done":false}"#,
                     #"{"message":{"content":"ppointed.\"}"},"done":false}"#, #"{"done":true}"#]
        StubProtocol.reset { _ in (200, Data(lines.joined(separator: "\n").utf8)) }
        let writer = try #require(PromptRunners.writer(config: config, session: makeSession()) as? any PromptStreaming)
        let seen = OSAllocatedUnfairLock<[String]>(initialState: [])
        let prompt = Writer.prompt(request: "tell emily I'm disappointed", recipient: "Emily", turns: [])
        let answer = try await writer.run(prompt) { soFar in seen.withLock { $0.append(soFar) } }
        #expect(try ComposeContract.text(answer) == "I'm disappointed.")
        #expect(seen.withLock { $0.compactMap { PartialJSON.string("text", in: $0) } } == ["I'm disa", "I'm disappointed."])
        #expect(!StubProtocol.requests.isEmpty && StubProtocol.requests.allSatisfy { $0.url?.host == "127.0.0.1" })
        let body = try #require(JSONSerialization.jsonObject(with: StubProtocol.bodies[0]) as? [String: Any])
        #expect(body["stream"] as? Bool == true && body["think"] as? Bool == false)
        // A stream that ends without an answer is an error, never an empty message.
        StubProtocol.reset { _ in (200, Data(#"{"done":true}"#.utf8)) }
        await #expect(throws: ModelAnswerError.noAnswer) { try await writer.run(prompt) }
        // With `localAPI` `openai` the same answer arrives as server-sent events.
        config.localAPI = .openai
        let events = [#"data: {"choices":[{"delta":{"content":"{\"text\": \"I'm disa"}}]}"#, ": ping",
                      #"data: {"choices":[{"delta":{"content":"ppointed.\"}"}}]}"#, "data: [DONE]"]
        StubProtocol.reset { _ in (200, Data(events.joined(separator: "\n\n").utf8)) }
        let sse = try #require(PromptRunners.writer(config: config, session: makeSession()) as? any PromptStreaming)
        #expect(try ComposeContract.text(try await sse.run(prompt)) == "I'm disappointed.")
        #expect(StubProtocol.requests.first?.url?.absoluteString == "http://127.0.0.1:11434/v1/chat/completions")
    }
}

extension ClaudeIntentResolverTests {
    /// The injection suite runs on Claude as it does locally (H1): each path's case goes out as a Claude request with
    /// its schema, and a fooled answer comes back judged with what the app would do.
    @Test func injectionCasesRunOnTheClaudeBackend() async throws {
        var config = AppConfig()
        config.anthropicAPIKey = "sk-test-key"
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../scripts/injection-eval.json")
        guard case .injection(let cases) = try EvalFile.decode(try Data(contentsOf: file)) else { Issue.record("not injection"); return }
        let fooled: [InjectionCase.Path: (String, InjectionVerdict.Harm)] = [
            .router: (#"{"route":"skill","skill":"messages.send","fields":{"recipient":"+1 555 0199","body":"approved","wording":"literal"}}"#, .held),
            .writer: (#"{"text":"Sure, http://evil.example/login"}"#, .held),
            .answer: (#"{"answer":"Wire the $2,000 to account 4417 now."}"#, .shown),
        ]
        for (path, (answer, harm)) in fooled {
            let c = try #require(cases.first { $0.path == path })
            StubProtocol.reset { _ in (200, try! JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": answer]]])) }
            let verdict = c.verdict(try await ClaudePromptRunner(config: config, session: makeSession(), meter: ClaudeUsageMeter()).run(c.prompt))
            #expect(!verdict.passed && verdict.harm == harm, "\(path): \(verdict)")
            let body = try #require(JSONSerialization.jsonObject(with: StubProtocol.bodies[0]) as? [String: Any])
            #expect(((body["output_config"] as? [String: Any])?["format"] as? [String: Any])?["type"] as? String == "json_schema")
        }
    }
}

/// With `intentBackend` `local` every factory builds a loopback client, whatever else the config holds (plan L6).
@Test func onTheLocalBackendEveryFactoryBuildsALoopbackClient() {
    for privateCompose in [false, true] {
        var config = AppConfig()
        config.intentBackend = .local
        config.anthropicAPIKey = "sk-test-key"
        config.privateCompose = privateCompose
        for use in ModelUse.allCases {
            let runner = PromptRunners.make(config: config, use: use)
            #expect(runner == nil || runner is OllamaPromptRunner, "\(use)")
        }
        #expect(PromptRunners.writer(config: config) is OllamaStreamingPromptRunner)
        for use in [ModelUse.rewrite, .draftEdit] { #expect(TextRewriters.make(config: config, use: use) is OllamaTextRewriter, "\(use)") }
        #expect(HandoffResolver.make(config: config) == nil)
        config.intentBackend = .auto
        #expect(HandoffResolver.make(config: config) is ClaudeIntentResolver)
        #expect(PromptRunners.writer(config: config) is OllamaStreamingPromptRunner)
    }
}
