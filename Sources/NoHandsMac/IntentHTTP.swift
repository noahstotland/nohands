import Foundation
import NoHandsCore

/// Refuses every redirect so request headers can never be forwarded to another host.
final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// One request, no retries, raced against a hard deadline. Shared by the Claude and Ollama resolvers.
/// Non-2xx responses are returned to the caller, not thrown.
enum IntentHTTP {
    static func send(_ request: URLRequest, session: URLSession,
                     deadline: Duration) async throws(IntentError) -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await race(request, session: session, deadline: deadline)
            guard let http = response as? HTTPURLResponse else {
                throw IntentError.network(NSError(domain: "NoHands.IntentHTTP", code: 0))
            }
            return (data, http)
        } catch {
            throw mapped(error)
        }
    }

    /// How a transport error reaches the caller; no request details survive.
    static func mapped(_ error: any Error) -> IntentError {
        switch error {
        case let e as IntentError: e
        case is CancellationError: .cancelled
        case let e as URLError where e.code == .cancelled: .cancelled
        case let e as URLError where e.code == .timedOut: .timeout
        default: .network(scrubbed(error))
        }
    }

    /// One streamed response (NH-206): its head, then each line of the body. Redirects are refused as in `send`. A
    /// non-2xx ends the stream with `IntentError.http` and the start of the body; the request's `timeoutInterval` is
    /// the longest gap between lines. Cancelling the consumer cancels the request.
    enum Piece: Sendable, Equatable {
        case head(status: Int, retryAfter: String?)
        case line(String)
    }

    static let errorBodyLimit = 800

    static func lines(_ request: URLRequest, session: URLSession) -> AsyncThrowingStream<Piece, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirectDelegate())
                    guard let http = response as? HTTPURLResponse else {
                        throw IntentError.network(NSError(domain: "NoHands.IntentHTTP", code: 0))
                    }
                    continuation.yield(.head(status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "retry-after")))
                    guard (200..<300).contains(http.statusCode) else {
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count >= errorBodyLimit { break }
                        }
                        throw IntentError.http(http.statusCode, String(String(decoding: body, as: UTF8.self).prefix(errorBodyLimit / 4)))
                    }
                    // Server-sent events end a line only at LF (or CRLF); `bytes.lines` would also split at U+2028,
                    // U+2029 and U+0085, cutting an event, and so a tool input, in two.
                    var splitter = EventLines()
                    for try await byte in bytes {
                        if let line = splitter.push(byte) { continuation.yield(.line(line)) }
                    }
                    if let last = splitter.flush() { continuation.yield(.line(last)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: mapped(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Races the request against the deadline; the loser is cancelled.
    private static func race(_ request: URLRequest, session: URLSession,
                             deadline: Duration) async throws -> (Data, URLResponse) {
        try await withThrowingTaskGroup(of: (Data, URLResponse)?.self) { group in
            group.addTask { try await session.data(for: request, delegate: NoRedirectDelegate()) }
            group.addTask { try await Task.sleep(for: deadline); return nil }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw IntentError.timeout }
            guard let result = first else { throw IntentError.timeout }
            return result
        }
    }

    /// Keep only domain/code of the underlying error so no request details can leak.
    static func scrubbed(_ error: Error) -> Error {
        let ns = error as NSError
        return NSError(domain: ns.domain, code: ns.code)
    }
}
