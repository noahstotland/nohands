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
    /// The runner `ModelRoute` names for `use`; nil when nothing may be sent.
    public static func make(config: AppConfig, use: ModelUse = .task, session: URLSession = .shared) -> (any PromptRunning)? {
        switch ModelRoute.host(for: use, config: config) {
        case .claude?: ClaudePromptRunner(config: config, session: session)
        case .loopback?: OllamaPromptRunner(config: config, session: session)
        case nil: nil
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

/// A runner that can show its answer while it is generated (the writer streams into the draft card, L3).
public protocol PromptStreaming: PromptRunning {
    /// Runs `prompt`, calling `partial` with the answer's JSON text so far each time more arrives; returns the whole
    /// answer, as `run` does.
    func run(_ prompt: ModelPrompt, partial: @escaping @Sendable (String) async -> Void) async throws -> String
}

extension PromptRunners {
    /// The writer's runner for the backend in effect: on the local backend it streams from Ollama on loopback and
    /// nothing else (the Claude key is never read); on Claude one request whose text arrives whole. Nil when off.
    /// With `privateCompose` the writer is the local one on either backend (plan L6).
    public static func writer(config: AppConfig, session: URLSession = .shared) -> (any PromptRunning)? {
        switch ModelRoute.host(for: .writer, config: config) {
        case .claude?: ClaudePromptRunner(config: config, session: session)
        case .loopback?: OllamaStreamingPromptRunner(config: config, session: session)
        case nil: nil
        }
    }
}

/// `OllamaPromptRunner` with `"stream": true`: the same loopback URL, model, `think` off and deadline
/// (`localLlmDeadlineMs` for the whole answer). Each line Ollama sends holds the next piece of the answer.
public struct OllamaStreamingPromptRunner: PromptStreaming {
    let config: AppConfig
    let session: URLSession
    let think: OllamaThink?
    public var model: String { config.resolvedLocalModel }

    public init(config: AppConfig, session: URLSession = .shared, think: OllamaThink? = .off) {
        self.config = config; self.session = session; self.think = think
    }

    public func run(_ prompt: ModelPrompt) async throws -> String { try await run(prompt) { _ in } }

    public func run(_ prompt: ModelPrompt, partial: @escaping @Sendable (String) async -> Void) async throws -> String {
        let deadline = Duration.milliseconds(config.localLlmDeadlineMs)
        var request = URLRequest(url: config.ollamaBaseURL.appendingPathComponent("api/chat"))
        request.httpMethod = "POST"
        request.timeoutInterval = TimeInterval(deadline.components.seconds) + 2
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = prompt.ollamaBody(model: config.resolvedLocalModel, think: think, stream: true)
        let session = self.session, sent = request
        return try await withThrowingTaskGroup(of: String?.self) { group in
            group.addTask { try await Self.read(sent, session: session, partial: partial) }
            group.addTask { try await Task.sleep(for: deadline); return nil }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let answer = first else { throw IntentError.timeout }
            return answer
        }
    }

    private static func read(_ request: URLRequest, session: URLSession,
                             partial: @escaping @Sendable (String) async -> Void) async throws -> String {
        var answer = ""
        do {
            for try await piece in IntentHTTP.lines(request, session: session) {
                guard case .line(let line) = piece, !line.isEmpty else { continue }
                guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
                if let error = object["error"] as? String {
                    throw IntentError.http(500, String(error.prefix(OllamaIntentResolver.bodyPrefixLimit)))
                }
                if let more = (object["message"] as? [String: Any])?["content"] as? String, !more.isEmpty {
                    answer += more
                    await partial(answer)
                }
                if object["done"] as? Bool == true { break }
            }
        } catch let e as IntentError {
            switch e {
            case .network(let underlying):
                let ns = underlying as NSError
                if ns.domain == NSURLErrorDomain, OllamaIntentResolver.refusedCodes.contains(ns.code) { throw IntentError.localUnavailable }
                throw e
            case .http(404, let text) where text.contains("not found"): throw IntentError.modelMissing
            default: throw e
            }
        }
        guard !answer.isEmpty else { throw ModelAnswerError.noAnswer }
        return answer
    }
}
