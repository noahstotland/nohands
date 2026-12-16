import Foundation
import NoHandsCore

/// Short tasks (plan L8): the model chooses among the front app's menu items and named controls, and each choice runs
/// through the same `act` as a model step, so `ShortcutGuard`, `PointClickGuard`, `TabGuard`, `MenuBarGuard`, the
/// spoken yes of `IrreversibleGuard` and the press-time check all apply unchanged. The flow itself is
/// `ShortTaskLoop`; this only observes, acts and settles.
extension TaskRunner {
    /// Runs one short task for `request` on the app in front. `choose` is the model call. A stop (`cancel`) ends it
    /// between and during steps. Throws what `choose` throws, and `ModelAnswerError` for an answer off the schema.
    public func runShortTask(request: String, mode: Mode, choose: (ModelPrompt) async throws -> String) async throws -> ShortTaskEnd {
        cancelled = false
        stepsRun = 0
        taskHarness = .native   // the labels the choices use come from the native walk
        _ = executor.takeReadings()
        _ = executor.takeFound()
        var (observation, labels) = await observeTimed(mode: mode).result
        if isCancelled { return .stopped(nil) }
        let first = ShortTaskView(screen: observation, menus: executor.menus.entries())
        var n = 0
        let end = try await ShortTaskLoop.run(request: request, first: first, choose: choose, act: { action, chosen in
            n += 1
            let intent = Self.clipped(chosen.name, to: Self.questionLimit)
            onStatus?(.running("step \(n) · \(intent)"))
            switch await act([action], n: n, intent: intent, goal: request, mode: mode, labels: labels, observation: observation,
                             picture: nil, pointsNeedPicture: true, bindNames: false) {
            case .end(let outcome, let hud):
                if case .stopped = outcome { return .ended(.stopped(hud)) }
                return .ended(.failed(hud ?? PipelineText.hud(for: outcome)))
            case .acted(let failure, _):
                stepsRun = n
                if isCancelled { return .ended(.stopped(nil)) }
                (observation, labels) = await settle(mode: mode, readings: executor.takeReadings(), after: [action],
                                                     found: executor.takeFound())
                if isCancelled { return .ended(.stopped(nil)) }
                return .ran(failure: failure, after: ShortTaskView(screen: observation))
            }
        }, stopped: { isCancelled })
        // A held mouse button never outlives a task that acted and did not finish.
        if case .done = end {} else if n > 0 { executor.releaseAll() }
        return end
    }
}
