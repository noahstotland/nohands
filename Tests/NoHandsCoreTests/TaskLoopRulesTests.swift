import Testing
import Foundation
@testable import NoHandsCore

@Test func retryPolicyRetriesTransientFailuresInsideTheBudget() {
    typealias F = RetryPolicy.Failure
    let deadline: Duration = .seconds(12)   // budget 30 s
    // (failure, retry number, retry-after, elapsed, jitter, expected wait or nil for give up)
    let table: [(F, Int, Duration?, Duration, Double, Duration?)] = [
        (.timeout, 1, nil, .zero, 0, .milliseconds(250)),
        (.connection, 1, nil, .zero, 1, .milliseconds(500)),
        (.http(429), 2, nil, .zero, 1, .seconds(1)),
        (.http(529), 1, nil, .zero, 0.5, .milliseconds(375)),
        (.http(500), 1, nil, .zero, 0, .milliseconds(250)),
        (.http(503), 1, nil, .zero, 0, .milliseconds(250)),
        // Not transient: other 4xx and anything that is not a network failure.
        (.http(400), 1, nil, .zero, 0, nil),
        (.http(401), 1, nil, .zero, 0, nil),
        (.http(404), 1, nil, .zero, 0, nil),
        (.http(408), 1, nil, .zero, 0, nil),
        (.other, 1, nil, .zero, 0, nil),
        // At most two retries.
        (.timeout, 3, nil, .zero, 0, nil),
        // Retry-after is the least wait, and must fit the budget.
        (.http(429), 1, .seconds(3), .zero, 0, .seconds(3)),
        (.http(429), 1, .seconds(20), .zero, 0, nil),
        (.http(429), 1, .milliseconds(100), .zero, 1, .milliseconds(500)),
        // A timed-out first call (12 s) leaves room for one more; two (24 s) do not.
        (.timeout, 1, nil, .seconds(12), 0, .milliseconds(250)),
        (.timeout, 2, nil, .seconds(24), 0, nil),
        // Jitter outside 0..<1 is clamped.
        (.timeout, 1, nil, .zero, 7, .milliseconds(500)),
        (.timeout, 1, nil, .zero, -1, .milliseconds(250)),
    ]
    for (failure, retry, after, elapsed, jitter, want) in table {
        let got = RetryPolicy.delay(for: failure, retry: retry, retryAfter: after, elapsed: elapsed, deadline: deadline, jitter: jitter)
        #expect(got == want, "\(failure) retry \(retry) after \(String(describing: after)) at \(elapsed)")
    }
}

@Test func retryAfterReadsSeconds() {
    let table: [(String?, Duration?)] = [
        ("2", .seconds(2)), (" 1.5 ", .milliseconds(1500)), ("0", .zero),
        (nil, nil), ("", nil), ("-1", nil), ("soon", nil), ("Wed, 21 Oct 2026 07:28:00 GMT", nil), ("inf", nil),
    ]
    for (header, want) in table { #expect(RetryPolicy.retryAfter(header) == want, "\(header ?? "nil")") }
}

@Test func doneIsConfirmedOnlyWhenItCameWithActions() {
    let click: [Action] = [.click(.label(1), button: .left, count: 1)]
    typealias V = DoneCheck.Verdict
    let table: [([Action], Bool, V)] = [
        ([], true, .accept(saveRoute: true)),
        ([], false, .accept(saveRoute: true)),
        (click, true, .confirm),
        (click, false, .accept(saveRoute: false)),
    ]
    for (actions, enabled, want) in table {
        #expect(DoneCheck.verdict(actions: actions, confirmEnabled: enabled) == want, "\(actions) \(enabled)")
    }
}
