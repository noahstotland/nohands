import Foundation
import NoHandsCore

/// The timeout of a wait for the user's spoken answer (plan P5): `timeout` on `sleep`, then longer while NoHands is
/// still saying its line, and until `timeout` after that line ended (`AnswerDeadline`). Returns early when cancelled.
@MainActor enum AnswerTimer {
    static func wait(_ timeout: Duration, line: (@MainActor () -> SpokenLine?)?,
                     sleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) async {
        let asked = ContinuousClock.now
        await sleep(timeout)
        guard let line else { return }
        while !Task.isCancelled, let more = AnswerDeadline.more(now: .now, asked: asked, timeout: timeout, spoken: line()) {
            try? await Task.sleep(for: more)
        }
    }
}
