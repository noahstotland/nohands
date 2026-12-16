import Foundation
import NoHandsCore

/// Sends one `ModelPrompt` and returns the JSON text the model answered with. One request, no retries, no tools. The
/// router, writer and rubric evals use it; L2 and L3 can too.
public protocol PromptRunning: Sendable {
    /// The model the answers come from, for reports.
    var model: String { get }
    func run(_ prompt: ModelPrompt) async throws -> String
}

public enum PromptRunners {
    /// The runner for the backend in effect; nil when the model is off.
    public static func make(config: AppConfig, session: URLSession = .shared) -> (any PromptRunning)? {
        switch config.effectiveBackend {
        case .claude: ClaudePromptRunner(config: config, session: session)
        case .local: OllamaPromptRunner(config: config, session: session)
        case .off: nil
        }
    }
}

/// Claude: `intentModel` and `intentEffort`, `llmDeadlineMs`. The key goes in the header only; tokens go to the meter.
public struct ClaudePromptRunner: PromptRunning {
    let config: AppConfig
    let session: URLSession
    let baseURL: URL
    let meter: ClaudeUsageMeter
    public var model: String { config.intentModel }

    public init(config: AppConfig, session: URLSession = .shared, baseURL: URL = ClaudeIntentResolver.endpoint,
                meter: ClaudeUsageMeter = .shared) {
        self.config = config; self.session = session; self.baseURL = baseURL; self.meter = meter
    }

    public func run(_ prompt: ModelPrompt) async throws -> String {
        guard let key = config.anthropicAPIKey, !key.isEmpty else { throw IntentError.noAPIKey }
        let data = try await ClaudeIntentResolver.send(url: baseURL, key: key,
                                                       body: prompt.claudeBody(model: config.intentModel, effort: config.intentEffort),
                                                       session: session, deadline: .milliseconds(config.llmDeadlineMs))
        meter.record(ClaudeUsage.from(response: data))
        return try ModelPrompt.payload(fromClaude: data)
    }
}

/// The local model on loopback (`ollamaBaseURL` keeps the loopback check): `resolvedLocalModel`, `localLlmDeadlineMs`.
public struct OllamaPromptRunner: PromptRunning {
    let config: AppConfig
    let session: URLSession
    /// Ollama's `think` field, off unless a bake-off asks otherwise; nil sends none (the model's default).
    let think: OllamaThink?
    public var model: String { config.resolvedLocalModel }

    public init(config: AppConfig, session: URLSession = .shared, think: OllamaThink? = .off) {
        self.config = config; self.session = session; self.think = think
    }

    public func run(_ prompt: ModelPrompt) async throws -> String {
        let data = try await OllamaIntentResolver.send(prompt.ollamaBody(model: config.resolvedLocalModel, think: think), config: config,
                                                       session: session, deadline: .milliseconds(config.localLlmDeadlineMs))
        return try ModelPrompt.payload(fromOllama: data)
    }
}
