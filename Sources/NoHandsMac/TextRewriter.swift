import Foundation
import NoHandsCore

/// Asks the model to rewrite one piece of text. One request, no retries, no tools: the only thing that comes back is a
/// string, which the executor cleans and types over the text it came from.
public protocol TextRewriting: Sendable {
    func rewrite(_ text: String, _ instruction: RewriteInstruction) async throws -> String
    /// Rewrites a message on the draft card (plan C4): the same request with `RewriteRequestBuilder.draftSystemPrompt`.
    func rewriteDraft(_ text: String, _ instruction: RewriteInstruction) async throws -> String
}

extension TextRewriting {
    public func rewriteDraft(_ text: String, _ instruction: RewriteInstruction) async throws -> String {
        try await rewrite(text, instruction)
    }
}

/// The rewriter for the backend in effect; nil when the model is off.
public enum TextRewriters {
    /// `use` is `.rewrite` (selected text) or `.draftEdit` (the draft card, local with `privateCompose`).
    public static func make(config: AppConfig, use: ModelUse = .rewrite, session: URLSession = .shared) -> (any TextRewriting)? {
        switch ModelRoute.host(for: use, config: config) {
        case .claude?: ClaudeTextRewriter(config: config, session: session)
        case .loopback?: OllamaTextRewriter(config: config, session: session)
        case nil: nil
        }
    }
}

/// Rewrites with Claude: the configured model and effort, `llmDeadlineMs`. Token counts go to the session meter.
/// The text and the answer are never logged, only counts.
public actor ClaudeTextRewriter: TextRewriting {
    private let config: AppConfig
    private let session: URLSession
    private let baseURL: URL
    private let deadline: Duration
    private let meter: ClaudeUsageMeter

    /// `baseURL` and `deadline` exist for tests; production uses the defaults.
    public init(config: AppConfig, session: URLSession = .shared, baseURL: URL = ClaudeIntentResolver.endpoint,
                deadline: Duration? = nil, meter: ClaudeUsageMeter = .shared) {
        self.config = config; self.session = session; self.baseURL = baseURL; self.meter = meter
        self.deadline = deadline ?? .milliseconds(config.llmDeadlineMs)
    }

    public func rewrite(_ text: String, _ instruction: RewriteInstruction) async throws -> String {
        try await rewrite(text, instruction, system: WritingPreference.adding(to: RewriteRequestBuilder.systemPrompt, config.writingInstructions))
    }

    public func rewriteDraft(_ text: String, _ instruction: RewriteInstruction) async throws -> String {
        try await rewrite(text, instruction, system: WritingPreference.adding(to: RewriteRequestBuilder.draftSystemPrompt, config.writingInstructions))
    }

    private func rewrite(_ text: String, _ instruction: RewriteInstruction, system: String) async throws -> String {
        guard let key = config.anthropicAPIKey, !key.isEmpty else { throw IntentError.noAPIKey }
        let started = ContinuousClock.now
        let body = RewriteRequestBuilder.claudeBody(model: config.intentModel, effort: config.intentEffort,
                                                    subject: text, instruction: instruction, system: system)
        let data = try await ClaudeIntentResolver.send(url: baseURL, key: key, body: body, session: session, deadline: deadline)
        let used = ClaudeUsage.from(response: data)
        meter.record(used)
        let answer = try RewriteResult.decode(fromClaude: data)
        let ms = Int(started.duration(to: .now) / .milliseconds(1))
        PipelineLog.info("claude: rewrite \(instruction.kind) \(text.count)->\(answer.count) chars \(ms)ms \(ClaudeUsage.logFragment(used))")
        return answer
    }
}

/// Rewrites with the local model on loopback: the same model as the task loop, `localLlmDeadlineMs`.
public actor OllamaTextRewriter: TextRewriting {
    private let config: AppConfig
    private let session: URLSession
    private let deadline: Duration

    public init(config: AppConfig, session: URLSession = .shared, deadline: Duration? = nil) {
        self.config = config; self.session = session
        self.deadline = deadline ?? .milliseconds(config.localLlmDeadlineMs)
    }

    public func rewrite(_ text: String, _ instruction: RewriteInstruction) async throws -> String {
        try await rewrite(text, instruction, system: WritingPreference.adding(to: RewriteRequestBuilder.systemPrompt, config.writingInstructions))
    }

    public func rewriteDraft(_ text: String, _ instruction: RewriteInstruction) async throws -> String {
        try await rewrite(text, instruction, system: WritingPreference.adding(to: RewriteRequestBuilder.draftSystemPrompt, config.writingInstructions))
    }

    private func rewrite(_ text: String, _ instruction: RewriteInstruction, system: String) async throws -> String {
        let started = ContinuousClock.now
        let body = RewriteRequestBuilder.localBody(config.localAPI, model: config.resolvedLocalModel, subject: text,
                                                   instruction: instruction, system: system)
        let data = try await OllamaIntentResolver.send(body, config: config, session: session, deadline: deadline)
        let answer = try RewriteResult.decode(from: config.localAPI, data)
        let ms = Int(started.duration(to: .now) / .milliseconds(1))
        PipelineLog.info("ollama: rewrite \(instruction.kind) \(text.count)->\(answer.count) chars \(ms)ms")
        return answer
    }
}
