import Foundation
import NoHandsCore

public enum IntentError: Error {
    case noAPIKey
    case network(Error)
    case http(Int, String)
    case decode(IntentDecodeError)
    case timeout
    case cancelled
    case localUnavailable
    case modelMissing
    /// The request has an Ollama-only body and `localAPI` is `openai` (the classic loop, NH-389).
    case needsOllama
}

extension IntentError {
    /// How the task loop's retry policy sees this error (NH-194).
    var retryFailure: RetryPolicy.Failure {
        switch self {
        case .timeout: .timeout
        case .network: .connection
        case .http(let code, _): .http(code)
        case .noAPIKey, .decode, .cancelled, .localUnavailable, .modelMissing, .needsOllama: .other
        }
    }
}

public protocol IntentResolving: Sendable {
    func resolve(_ request: StepRequest) async throws -> IntentStep
    /// Asks for a plan for the goal alone (no screen content). nil means no plan; the task loop then runs as usual.
    /// A throw other than a cancel is treated as no plan by the caller.
    func plan(goal: String) async throws -> TaskPlan?
    /// The token counts of the Claude calls made since the last take, and clears them. Resolvers that do not call
    /// Claude return none.
    func takeUsage() async -> [ClaudeUsage]
    /// The `retry-after` the server sent with the last failed call, if any, and clears it. The task loop reads it after
    /// a transient failure (NH-194); resolvers that never see one return nil.
    func takeRetryAfter() async -> Duration?
    /// Streams the turns of a task conversation (NH-206); nil when the backend has no conversation loop.
    var conversation: (any ConversationTransport)? { get }
}

/// One task conversation's transport (NH-206).
public protocol ConversationTransport: Sendable {
    /// The server-sent event lines of one turn. An HTTP error, a timeout, a missing key or a cancel ends the stream
    /// with `IntentError`; a non-2xx keeps its `retry-after` for `IntentResolving.takeRetryAfter`.
    func turn(body: Data) async -> AsyncThrowingStream<String, any Error>
    /// Counts one finished turn's tokens, like any other call (`takeUsage`, the session meter).
    func record(_ usage: ClaudeUsage?) async
}

extension IntentResolving {
    public func plan(goal: String) async throws -> TaskPlan? { nil }

    public func takeUsage() async -> [ClaudeUsage] { [] }

    public func takeRetryAfter() async -> Duration? { nil }

    public var conversation: (any ConversationTransport)? { nil }

    /// One-shot convenience: step 1 of a fresh request, returning just the actions.
    public func resolve(_ transcript: String, context: IntentContext) async throws -> [Action] {
        try await resolve(StepRequest(oneShot: transcript, context: context)).actions
    }
}

/// Sends one request to the Anthropic Messages API and decodes the actions. A reply cut off at the token limit is asked
/// again once with a higher limit; any other retry is the task loop's (`RetryPolicy`).
/// The API key lives only in the request header; it is never logged or put in an error.
public actor ClaudeIntentResolver: IntentResolving {
    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let bodyPrefixLimit = 200

    let config: AppConfig
    let session: URLSession
    let baseURL: URL
    let deadline: Duration
    let meter: ClaudeUsageMeter
    /// Usage of each call since the last `takeUsage`. A command's tokens are read once, when its task ends.
    var usage: [ClaudeUsage] = []
    /// The last failed call's `retry-after`, until `takeRetryAfter` reads it.
    var retryAfter: Duration?
    /// `max_tokens` for the one retry of a step reply cut off at the usual limit.
    static let truncatedRetryMaxTokens = 4096

    /// `baseURL` and `deadline` exist for tests; production uses the defaults.
    public init(config: AppConfig, session: URLSession = .shared,
                baseURL: URL = ClaudeIntentResolver.endpoint,
                deadline: Duration? = nil,
                meter: ClaudeUsageMeter = .shared) {
        self.config = config
        self.meter = meter
        self.session = session
        self.baseURL = baseURL
        self.deadline = deadline ?? .milliseconds(config.llmDeadlineMs)
    }

    /// The one place a Claude `URLRequest` is set up, shared by real steps, plans and the connection check.
    static func makeRequest(url: URL, key: String, deadline: Duration, body: Data) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = TimeInterval(deadline.components.seconds) + 2
        for (name, value) in ClaudeRequestBuilder.headers(key) { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    public func resolve(_ stepRequest: StepRequest) async throws -> IntentStep {
        do {
            return try await resolveOnce(stepRequest, maxTokens: nil)
        } catch IntentError.decode(.truncated) {
            PipelineLog.info("claude: step \(stepRequest.step) cut off at the token limit, asking again with \(Self.truncatedRetryMaxTokens)")
            return try await resolveOnce(stepRequest, maxTokens: Self.truncatedRetryMaxTokens)
        }
    }

    /// One step call; `maxTokens` nil is the builder's usual limit.
    private func resolveOnce(_ stepRequest: StepRequest, maxTokens: Int?) async throws -> IntentStep {
        let started = ContinuousClock.now
        let builder = makeBuilder()
        let data = try await post(key: try apiKey()) {
            do {
                if let maxTokens { return try builder.body(request: stepRequest, maxTokens: maxTokens) }
                return try builder.body(request: stepRequest)
            } catch { throw IntentError.decode(.malformed("could not encode request")) }
        }
        // Counts and timing only; logged before decoding so a malformed step still shows its cache numbers.
        let ms = Int(started.duration(to: .now) / .milliseconds(1))
        let used = ClaudeUsage.from(response: data)
        meter.record(used)
        if let used { usage.append(used) }
        PipelineLog.info("claude: step \(stepRequest.step) \(ms)ms \(ClaudeUsage.logFragment(used))")
        do {
            return try IntentDecoder.step(fromResponse: data)
        } catch let e as IntentDecodeError {
            throw IntentError.decode(e)
        }
    }

    public func plan(goal: String) async throws -> TaskPlan? {
        let started = ContinuousClock.now
        let builder = makeBuilder()
        let data = try await post(key: try apiKey()) {
            do { return try builder.planBody(goal: goal) } catch { throw IntentError.decode(.malformed("could not encode request")) }
        }
        let ms = Int(started.duration(to: .now) / .milliseconds(1))
        let plan = TaskPlan.decode(fromResponse: data)
        let used = ClaudeUsage.from(response: data)
        meter.record(used)
        if let used { usage.append(used) }
        PipelineLog.info("claude: plan \(ms)ms \(plan.map { "\($0.steps.count) steps" } ?? "none") \(ClaudeUsage.logFragment(used))")
        return plan
    }

    public func takeUsage() async -> [ClaudeUsage] {
        defer { usage = [] }
        return usage
    }

    public func takeRetryAfter() async -> Duration? {
        defer { retryAfter = nil }
        return retryAfter
    }

    private func makeBuilder() -> ClaudeRequestBuilder {
        ClaudeRequestBuilder(model: config.intentModel, effort: config.intentEffort, vision: config.visionEnabled)
    }

    private func apiKey() throws -> String {
        guard let key = config.anthropicAPIKey, !key.isEmpty else { throw IntentError.noAPIKey }
        return key
    }

    /// One POST of `body()` with the key in the header only; returns the 2xx response body. A non-2xx keeps its
    /// `retry-after` for `takeRetryAfter`.
    private func post(key: String, body: () throws -> Data) async throws -> Data {
        retryAfter = nil
        let request = Self.makeRequest(url: baseURL, key: key, deadline: deadline, body: try body())
        let (data, http) = try await IntentHTTP.send(request, session: session, deadline: deadline)
        if !(200..<300).contains(http.statusCode) {
            retryAfter = RetryPolicy.retryAfter(http.value(forHTTPHeaderField: "retry-after"))
        }
        return try Self.checked(data, http)
    }

    /// The one Claude POST, shared with the rewrite request: key in the header only, 2xx body back, else `IntentError.http`.
    static func send(url: URL, key: String, body: Data, session: URLSession, deadline: Duration) async throws -> Data {
        let request = makeRequest(url: url, key: key, deadline: deadline, body: body)
        let (data, http) = try await IntentHTTP.send(request, session: session, deadline: deadline)
        return try checked(data, http)
    }

    /// The body of a 2xx response; anything else is `IntentError.http` with the status and the start of the body.
    private static func checked(_ data: Data, _ http: HTTPURLResponse) throws -> Data {
        if !(200..<300).contains(http.statusCode) {
            let text = String(decoding: data.prefix(bodyPrefixLimit * 4), as: UTF8.self)
            throw IntentError.http(http.statusCode, String(text.prefix(bodyPrefixLimit)))
        }
        return data
    }

}

/// The request context plus the exact label snapshot it numbered, so `.label(n)` actions can be resolved
/// against what the model was shown.
public struct IntentContextBundle: Sendable {
    public var context: IntentContext
    public var labels: [Int: UIElementInfo]
    public var observation: ScreenObservation
}

public enum IntentContextBuilder {
    public static func make(elements: ElementProviding, mode: Mode, maxElements: Int = 60,
                            overlay: OverlayState = .none) -> IntentContext {
        makeBundle(elements: elements, mode: mode, maxElements: maxElements, overlay: overlay).context
    }

    /// `labels` holds only the elements actually listed in the context (titled, within `maxElements`).
    public static func makeBundle(elements: ElementProviding, mode: Mode, maxElements: Int = 60,
                                  overlay: OverlayState = .none) -> IntentContextBundle {
        let (observation, snapshot) = ScreenObserver(ax: elements, maxElements: maxElements)
            .observe(mode: mode, overlay: overlay)
        let context = IntentContext(frontmostApp: observation.app, mode: mode,
                                    labeledElements: observation.elements.map { (number: $0.number, title: $0.title) },
                                    overlay: observation.overlay)
        return IntentContextBundle(context: context, labels: snapshot, observation: observation)
    }
}
