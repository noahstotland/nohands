import Foundation

/// When a failed model call is asked again (NH-194). Pure: the task loop maps its errors to `Failure`, measures the
/// time, draws the jitter and sleeps.
public enum RetryPolicy {
    /// Why a call failed, as far as retrying cares.
    public enum Failure: Equatable, Sendable {
        case timeout
        /// The connection failed or was reset before an HTTP status arrived.
        case connection
        case http(Int)
        /// Anything else: no key, a decode failure, the local model missing or not running.
        case other

        /// A short, payload-free name for the log.
        public var label: String {
            switch self {
            case .timeout: "timeout"
            case .connection: "connection"
            case .http(let code): "http \(code)"
            case .other: "other"
            }
        }
    }

    public static let maxRetries = 2
    static let baseDelay: Duration = .milliseconds(500)
    static let maxDelay: Duration = .seconds(4)
    /// A retry may not end past this many call deadlines after the step's first call.
    static let budgetFactor = 2.5

    /// Timeouts, connection failures, 429 and every 5xx (529 "overloaded" included). Any other 4xx is the request's
    /// fault and fails the same way again.
    public static func isTransient(_ failure: Failure) -> Bool {
        switch failure {
        case .timeout, .connection: true
        case .http(let code): code == 429 || (500...599).contains(code)
        case .other: false
        }
    }

    /// A `retry-after` header in seconds (whole or decimal). An HTTP date, a negative number or anything else is nil.
    public static func retryAfter(_ header: String?) -> Duration? {
        guard let text = header?.trimmingCharacters(in: .whitespaces), let seconds = Double(text),
              seconds.isFinite, seconds >= 0, seconds < 86_400 else { return nil }
        return .milliseconds(Int((seconds * 1000).rounded()))
    }

    /// How long to wait before retry number `retry` (1-based), or nil to give up. The backoff is 500 ms doubled per
    /// retry and capped at 4 s, with equal jitter (`jitter` in 0..<1 keeps half of it fixed); a `retryAfter` from the
    /// server is the least it waits. A retry is refused when it could end past the step's budget: `elapsed` since the
    /// first call, plus the wait, plus one more `deadline`, may not exceed `budgetFactor` deadlines.
    public static func delay(for failure: Failure, retry: Int, retryAfter: Duration?, elapsed: Duration,
                             deadline: Duration, jitter: Double) -> Duration? {
        guard isTransient(failure), retry >= 1, retry <= maxRetries else { return nil }
        let doubled = baseDelay * (1 << (retry - 1))
        let backoff = min(doubled, maxDelay)
        let spread = min(max(jitter, 0), 1)
        var wait = backoff * (0.5 + 0.5 * spread)
        if let retryAfter, retryAfter > wait { wait = retryAfter }
        guard elapsed + wait + deadline <= deadline * budgetFactor else { return nil }
        return wait
    }
}

/// Whether a `done` from the model ends the task now or is checked first (NH-194).
public enum DoneCheck {
    public enum Verdict: Equatable, Sendable {
        /// The task ends `done`. `saveRoute` says whether the steps may be saved as a route that worked.
        case accept(saveRoute: Bool)
        /// Run the actions, read the screen again and ask the model once more before ending.
        case confirm
    }

    /// A `done` with no actions was decided on the screen the model just saw: accepted, and a route may be saved.
    /// A `done` with actions is confirmed when the check is on; with it off it is accepted on the model's word, which
    /// is not enough to save a route.
    public static func verdict(actions: [Action], confirmEnabled: Bool) -> Verdict {
        if actions.isEmpty { return .accept(saveRoute: true) }
        return confirmEnabled ? .confirm : .accept(saveRoute: false)
    }
}
