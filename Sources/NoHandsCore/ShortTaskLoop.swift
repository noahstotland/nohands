import Foundation

/// What the short-task flow sees: the screen as the task loop observes it, and the front app's menu items (read only
/// for the first step; later steps choose in what the last one opened).
public struct ShortTaskView: Sendable, Equatable {
    public var screen: ScreenObservation
    public var menus: [MenuEntry]
    public init(screen: ScreenObservation, menus: [MenuEntry] = []) { self.screen = screen; self.menus = menus }
}

/// How the Mac side ran one chosen action: it ran (through every guard; `failure` is the guard's or the executor's
/// line) and the screen settled to `after`, or the flow ends here (a stop, or a spoken yes that never came).
public enum ShortTaskActed: Sendable {
    case ran(failure: String?, after: ShortTaskView)
    case ended(ShortTaskEnd)
}

/// How a short task ended.
public enum ShortTaskEnd: Equatable, Sendable {
    /// Every step worked; the line lists what was done.
    case done(String)
    /// Nothing offered fits: the request stays not supported. Never a guess.
    case notSupported(reason: String)
    /// A step did not work, or a guard refused it: one line saying which.
    case failed(String)
    /// A spoken stop, or a yes that never came (`line` says which when there is one).
    case stopped(String?)
}

/// The flow (plan L8), pure so it is tested with a fake screen: offer candidates, ask the model to choose, run the
/// choice as an existing action, check in code that it worked, and when it opened something, choose again in it. At
/// most `maxSteps` steps.
public enum ShortTaskLoop {
    public static let maxSteps = 3

    /// The row's line for a finished task: the steps done, in order.
    static func doneLine(_ done: [String]) -> String { done.joined(separator: ", then ") }

    /// "Width set to \"600\"", "File > Export To > PDF… (Export Your Document opened)": one step for "Done so far".
    public static func doneEntry(_ chosen: ShortTaskCandidate, action: Action, opened: String?) -> String {
        var line = chosen.name
        if case .setValue(_, let text) = action { line += " set to \"\(text)\"" }
        return line + (opened.map { " (\($0) opened)" } ?? "")
    }

    /// `choose` is the model call (it throws on a transport or cancel); `act` runs one action through the guards and
    /// settles; `stopped` is read between stages. A model answer that breaks the schema throws `ModelAnswerError`.
    public static func run(request: String, first: ShortTaskView,
                           choose: (ModelPrompt) async throws -> String,
                           act: (Action, ShortTaskCandidate) async -> ShortTaskActed,
                           stopped: () -> Bool,
                           isolation: isolated (any Actor)? = #isolation) async throws -> ShortTaskEnd {
        var view = first
        var done: [String] = []
        for step in 1...maxSteps {
            let candidates = step == 1
                ? ShortTaskCandidates.rank(request: request, menus: view.menus, elements: view.screen.elements)
                : ShortTaskCandidates.opened(request: request, elements: view.screen.elements)
            if candidates.isEmpty {
                return step == 1 ? .notSupported(reason: "nothing in \(view.screen.app) matches") : .done(doneLine(done))
            }
            let prompt = ShortTaskPrompt.prompt(request: request, app: view.screen.app, done: done, candidates: candidates)
            let payload = try await choose(prompt)
            if stopped() { return .stopped(nil) }
            switch try ShortTaskAnswer.decode(payload, count: candidates.count, stepsDone: done.count) {
            case .none(let reason):
                if step == 1 { return .notSupported(reason: reason) }
                return .failed("did \(doneLine(done)); nothing there finishes it")
            case .done:
                return .done(doneLine(done))
            case .pick(let n, let value):
                let chosen = candidates[n - 1]
                let action = chosen.action(value: value)
                switch await act(action, chosen) {
                case .ended(let end): return end
                case .ran(let failure, let after):
                    switch ShortTaskCheck.verdict(chosen, action: action, failure: failure, before: view.screen, after: after.screen) {
                    case .failed(let line): return .failed(line)
                    case .worked(let opened):
                        done.append(doneEntry(chosen, action: action, opened: opened))
                        view = after
                        // Nothing came up and no dialog is open to finish in: the step was the task.
                        if opened == nil, after.screen.surface == nil { return .done(doneLine(done)) }
                    }
                }
                if stopped() { return .stopped(nil) }
            }
        }
        return .done(doneLine(done))
    }
}
