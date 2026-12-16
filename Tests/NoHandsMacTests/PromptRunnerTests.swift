import Testing
import Foundation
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

        // A refusal or a missing key is an error, never an answer.
        StubProtocol.reset { _ in (200, try! JSONSerialization.data(withJSONObject: ["stop_reason": "refusal", "content": []])) }
        await #expect(throws: ModelAnswerError.refused) {
            try await ClaudePromptRunner(config: config, session: makeSession(), meter: ClaudeUsageMeter()).run(prompt)
        }
        var noKey = config; noKey.anthropicAPIKey = nil
        await #expect(throws: IntentError.self) { try await ClaudePromptRunner(config: noKey, session: makeSession()).run(prompt) }
    }
}
