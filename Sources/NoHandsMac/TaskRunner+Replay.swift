import Foundation
import NoHandsCore

/// Replaying a saved route without the model (NH-213). Every step goes through the same `act` as a model step, so the
/// guards, the spoken yes for an irreversible button, the press-time check and the executor's rechecks all apply.
extension TaskRunner {
    enum ReplayEnd { case ended(TaskOutcome), handOver(steps: Int, screen: Observed) }

    /// What the row and the corner panel show before a replayed step's intent.
    static let routePrefix = "route: "
    /// The History line that tells the model a replay ended and why.
    static let replayEnded = "replay a saved route"

    /// How a replay on the local router path ended (plan L9).
    public enum LocalReplay: Equatable, Sendable {
        /// No compiled route matched this request on this screen; nothing ran.
        case none
        /// A route started and stopped short (a target missing, a check not met): the request goes on as usual.
        case handedOver(steps: Int)
        /// The replay ended the request (done, stopped, or a spoken yes that never came).
        case ended(TaskOutcome)
    }

    /// Whether a replay could apply to `goal`, from the words alone: no screen read when it cannot.
    public func mayReplay(goal: String) -> Bool {
        guard config.routeReplay, let routes else { return false }
        return RouteMatcher.mayMatch(goal: goal, in: routes.routes)
    }

    /// Replays a saved route for a request on the local router path (plan L9), compiled from a task on either backend,
    /// with no model: the same match, guards and per-step checks as `run`. It never asks a model, so a miss ends the
    /// run instead of handing the task to a loop.
    public func replayRoute(goal: String, mode: Mode) async -> LocalReplay {
        guard mayReplay(goal: goal) else { return .none }
        replayOnly = true
        localReplay = .none
        defer { replayOnly = false }
        let outcome = await run(goal: goal, mode: mode)
        if case .none = localReplay { return .none }
        if case .handedOver = localReplay { return localReplay }
        return .ended(outcome)
    }

    /// The compiled route this request replays, if any: replay on, routes kept, not a follow-up, and an exact match.
    func routeToReplay(goal: String, observation: ScreenObservation, earlier: EarlierTask?, maxSteps: Int) -> RouteMatch? {
        guard config.routeReplay, let routes, earlier == nil else { return nil }
        return RouteMatcher.match(goal: goal, app: observation.app, url: observation.url, maxSteps: maxSteps, in: routes.routes)
    }

    /// Runs `match` from the first screen. Ends the task when every step ran and its check held (or on a stop, or a
    /// spoken yes that never came); otherwise hands the task to the normal loop with the steps used and the current
    /// screen, after recording why in History.
    func runReplay(_ match: RouteMatch, goal: String, mode: Mode, playbackGoal: String, observation first: ScreenObservation,
                   labels firstLabels: [Int: UIElementInfo], settled firstSettle: Duration) async -> ReplayEnd {
        var observation = first, labels = firstLabels, settled = firstSettle
        var replay = RouteReplay(route: match.compiled, values: match.values)
        let total = match.compiled.steps.count
        lastMatched = match.route
        routeSteps = 0
        PipelineLog.info("task: route replay of \(total) steps")
        var n = 0
        while true {
            if isCancelled { return .ended(await finish(.stopped)) }
            lastSeen = observation
            let move = replay.next(observation)
            switch move {
            case .look:
                await sleep(.milliseconds(RouteReplay.lookMs))
                if isCancelled { return .ended(await finish(.stopped)) }
                (observation, labels) = await observeTimed(mode: mode).result
                await annotateTabs(&observation)
                continue
            case .finish(let line):
                // A goal to play something is done when it plays.
                if MediaSignal.wantsPlayback(goal: playbackGoal), observation.media == .paused {
                    return handOver(match, reason: Self.notPlaying, n: n, total: total, screen: (observation, labels))
                }
                routeReplayed(match)
                PipelineLog.info("task: route replayed \(n) of \(total) steps, done")
                return .ended(await finish(.done(line)))
            case .handOver(let reason):
                return handOver(match, reason: reason, n: n, total: total, screen: (observation, labels))
            case .step(let step):
                n += 1
                let observeMs = observedMs
                let shown = Self.clipped(Self.routePrefix + step.intent, to: Self.questionLimit)
                onStatus?(.running("step \(n) · \(shown)"))
                trail.begin(number: n, intent: shown, actions: step.actions)
                trail.phase = .acting
                onTrail?(trail)
                let titles = labels.mapValues(\.title)
                let targets = Self.targets(step.actions, labels: labels, overlay: overlay.state)
                let failure: String?, actMs: Int
                switch await act(step.actions, n: n, intent: step.intent, goal: goal, mode: mode, labels: labels,
                                 observation: observation, picture: nil, pointsNeedPicture: true) {
                case .end(let outcome, let hud): return .ended(await finish(outcome, hud: hud))
                case .acted(let f, let ms): failure = f; actMs = ms
                }
                stepsRun = n
                routeSteps = n
                if failure != ActionExecutor.cancelled {
                    trail.end(number: n, failure: failure)
                    trail.phase = .reading
                    onTrail?(trail)
                }
                settleTimes.append(Self.ms(settled))
                let timing = StepTiming(observeMs: observeMs, modelMs: 0, actMs: actMs, settleMs: Self.ms(settled))
                stepTimings.append(timing)
                PipelineLog.info("task: step \(n) \(timing.line)")
                onStep?(n, step, settled, failure)
                if let failure, failure != ActionExecutor.cancelled { onStatus?(.running("step \(n) · \(shown) ✗ \(failure)")) }
                if isCancelled { return .ended(await finish(.stopped)) }
                record(StepRecord(intent: step.intent, actions: step.actions, failure: failure, targets: targets), names: titles)
                let readings = executor.takeReadings(), found = executor.takeFound()
                let acted = observation
                let start = beginSettle()
                (observation, labels) = await settle(mode: mode, readings: readings, after: step.actions, found: found)
                if isCancelled { return .ended(await finish(.stopped)) }
                await annotateTabs(&observation)
                settled = start.duration(to: .now)
                markScreenChange(from: acted, to: observation)
                // The failure is already on the step in History.
                if failure != nil { return handOver(match, reason: nil, n: n, total: total, screen: (observation, labels)) }
            }
        }
    }

    /// Ends the replay: why goes in History as a step with no actions (a step that ran keeps its own clean record, so
    /// the finished task can still be compiled), the route counts a failure, and the loop takes the screen.
    private func handOver(_ match: RouteMatch, reason: String?, n: Int, total: Int, screen: Observed) -> ReplayEnd {
        if let reason { record(StepRecord(intent: Self.replayEnded, actions: [], failure: reason)) }
        routeFailed(match)
        PipelineLog.info("task: route handed over after \(n) of \(total) steps (\(reason ?? "a step failed"))")
        return .handOver(steps: n, screen: screen)
    }

    /// One more failure on the route, or drop it at the second in a row. A task that still finishes saves its route
    /// with the count carried, so the next failure of the route learned from it counts as the second.
    func routeFailed(_ match: RouteMatch) {
        guard let routes else { return }
        if let updated = RouteReplay.failed(match.route) {
            routes.save(updated)
            lastMatched = updated
            carriedFailures = updated.compiled?.failures ?? 0
        } else {
            routes.remove([match.route])
            lastMatched = nil
            carriedFailures = 0
            PipelineLog.info("task: route dropped after \(RouteReplay.maxFailures) failed replays in a row")
        }
    }

    /// Every step replayed: the route's failure count goes back to 0.
    func routeReplayed(_ match: RouteMatch) {
        let updated = RouteReplay.succeeded(match.route)
        if updated != match.route { routes?.save(updated) }
        lastMatched = updated
    }
}
