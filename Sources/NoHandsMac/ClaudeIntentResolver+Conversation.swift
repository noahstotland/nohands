import Foundation
import NoHandsCore
import os

/// The conversation loop's transport (NH-206): the same key, endpoint, headers and redirect refusal as a step call,
/// streamed. Usage goes to the same `takeUsage` list and session meter.
extension ClaudeIntentResolver: ConversationTransport {
    public nonisolated var conversation: (any ConversationTransport)? { self }

    public func turn(body: Data) -> AsyncThrowingStream<String, any Error> {
        retryAfter = nil
        cachedPrefixAt.withLock { $0 = .now }
        guard let key = config.anthropicAPIKey, !key.isEmpty else {
            return AsyncThrowingStream { $0.finish(throwing: IntentError.noAPIKey) }
        }
        var request = Self.makeRequest(url: baseURL, key: key, deadline: deadline, body: body)
        // The longest gap between lines, the first one included.
        request.timeoutInterval = TimeInterval(deadline.components.seconds)
        let pieces = IntentHTTP.lines(request, session: session)
        return AsyncThrowingStream { continuation in
            // Runs on this actor, so the `retry-after` is kept before the stream ends.
            let task = Task {
                do {
                    for try await piece in pieces {
                        switch piece {
                        case .head(let status, let after):
                            if !(200..<300).contains(status) { self.retryAfter = RetryPolicy.retryAfter(after) }
                        case .line(let line): continuation.yield(line)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func record(_ used: ClaudeUsage?) {
        meter.record(used)
        if let used { usage.append(used) }
    }
}

/// When a request last sent the conversation prefix (a turn or a warm-up): the prompt cache holds it for 5 minutes.
private let cachedPrefixAt = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)

extension ClaudeIntentResolver {
    /// A warm-up this soon after the prefix was last sent would only read the cache.
    static let warmUpGap: Duration = .seconds(240)

    /// Early start (NH-227): sends `body` (`ConversationRequestBuilder.warmUpBody`, `max_tokens` 0: prefill only, no
    /// output billed) so the prompt cache and the connection are ready for the task's first turn. Skipped with no key
    /// or when the prefix went out within `warmUpGap`. Its usage counts like any call's; a failure is logged and dropped.
    public func warmUp(body: Data) async {
        guard let key = config.anthropicAPIKey, !key.isEmpty else { return }
        let due = cachedPrefixAt.withLock { last -> Bool in
            if let last, last.duration(to: .now) < Self.warmUpGap { return false }
            last = .now
            return true
        }
        guard due else { return }
        let request = Self.makeRequest(url: baseURL, key: key, deadline: deadline, body: body)
        do {
            let (data, http) = try await IntentHTTP.send(request, session: session, deadline: deadline)
            guard (200..<300).contains(http.statusCode) else {
                PipelineLog.info("claude: warm-up http \(http.statusCode)")
                return
            }
            let used = ClaudeUsage.from(response: data)
            meter.record(used)
            PipelineLog.info("claude: warm-up \(ClaudeUsage.logFragment(used))")
        } catch {
            PipelineLog.info("claude: warm-up failed")
        }
    }
}
