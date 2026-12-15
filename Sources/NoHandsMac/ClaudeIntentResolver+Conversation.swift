import Foundation
import NoHandsCore

/// The conversation loop's transport (NH-206): the same key, endpoint, headers and redirect refusal as a step call,
/// streamed. Usage goes to the same `takeUsage` list and session meter.
extension ClaudeIntentResolver: ConversationTransport {
    public nonisolated var conversation: (any ConversationTransport)? { self }

    public func turn(body: Data) -> AsyncThrowingStream<String, any Error> {
        retryAfter = nil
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
