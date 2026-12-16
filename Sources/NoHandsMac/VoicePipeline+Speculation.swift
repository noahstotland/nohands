import Foundation
import NoHandsCore

/// One speculative router call (plan P1): the router's call, and the chain plan call when the router asks for one (a
/// read, `SpeculativeStep`), on words still being spoken. It shows nothing and logs nothing; it only holds the answer.
@MainActor final class SpeculativeFlight {
    let request: RouterRequest
    private let task: Task<RouterResult, any Error>

    init(request: RouterRequest, model: any PromptRunning) {
        self.request = request
        task = Task {
            var routed = try request.decode(try await model.run(request.prompt))
            if routed == .plansChain, SpeculativeStep.verdict(.planChain) == .runsNow {
                if Task.isCancelled { throw IntentError.cancelled }
                routed = try request.decodePlan(try await model.run(request.planPrompt))
            }
            return routed
        }
    }

    /// The answer, waiting for it if needed. Cancelling the waiting task (a spoken stop) cancels the call.
    func result() async throws -> RouterResult {
        let task = self.task
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Whether this call asked what `request` asks: the same app, note and offered commands (the words were matched by
    /// `SpeculationTracker.confirm`).
    func answers(_ request: RouterRequest) -> Bool {
        self.request.app == request.app && self.request.note == request.note && self.request.candidates == request.candidates
    }

    func cancel() { task.cancel() }
}
