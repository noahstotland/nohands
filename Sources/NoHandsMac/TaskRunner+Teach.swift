import Foundation
import NoHandsCore

/// An overlay that can put teach marks on the screen (plan U2). The marks never take a click or focus.
@MainActor public protocol Annotating: AnyObject {
    /// Shows `marks` in place of any shown; `line` is the step's line when the step starts waiting (nil while marking).
    func showMarks(_ marks: [ScreenMark], line: String?)
    func hideMarks()
}

/// Teach mode (plan U2): the agent marks the screen and says one line per step; the user does the step. Code, not
/// the model, says when the step is done.
extension TaskRunner {
    static let teachTimeout: Duration = .seconds(300)
    static let teachExpected = "the user did the step: the expected screen is showing. The fresh screen is below."
    static let teachLearner = "the user acted and the screen changed. The fresh screen is below."
    static let teachNext = "the user said next. The fresh screen is below."
    static let teachSkipped = "the user skipped this step: go on to the next one from the fresh screen below."
    static let teachNoDoIt = "the user asked you to do this step, but show_step gave no do_it: show it again with do_it."
    static let teachSaid = "the user spoke instead of doing the step"

    var annotator: (any Annotating)? { overlay as? any Annotating }

    /// An `annotate` call: the mark goes up at once, at the element by the turn's numbering or at a picture point.
    func putUp(_ id: String, _ mark: TeachMark, turn: ConversationTurn) {
        var shot: StepScreenshot?
        if case .image(let s)? = turn.picture { shot = s }
        switch mark.screenMark(labels: turn.labels, shot: shot) {
        case .failure(let r): turn.answer(id, "FAILED: \(r.reason)", error: true)
        case .success(let m):
            turn.marks.append(m)
            annotator?.showMarks(turn.marks, line: nil)
            teachWalk.apply(.point)
            turn.answer(id, "shown")
        }
    }

    /// Shows the step's line and waits until the user did it (`TeachAdvance`, read every `teachPoll`), or says a
    /// control or something else. Returns the `show_step` result; nil when the task ends (a stop, silence).
    func teachStep(_ step: TeachStep, id: String, turn: ConversationTurn, goal: String, mode: Mode) async -> ToolResult? {
        let n = turn.n, shown = Self.clipped(step.line, to: Self.questionLimit)
        teachWalk.apply(.show)
        annotator?.showMarks(turn.marks, line: step.line)
        onStatus?(.running("step \(n) · \(shown)"))
        trail.begin(number: n, intent: shown)
        trail.phase = .reading
        onTrail?(trail)
        learnerActed = false
        teachAdvanced = nil
        onPrompt?(.question(step.line))
        if isCancelled { return nil }
        // The screen as the step starts waiting, read as the poll reads it (the turn's own list may be a diff).
        let before = await observeTimed(mode: mode).result.observation
        if isCancelled { return nil }
        let poll = teachPoll, sleep = self.sleep
        let watcher = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await sleep(poll)
                guard let self, !Task.isCancelled, self.awaitedAnswer == .teach else { return }
                let now = await self.observeTimed(mode: mode).result.observation
                guard !Task.isCancelled, self.awaitedAnswer == .teach else { return }
                if let why = TeachAdvance.decide(expect: step.expect, before: before, now: now, learnerActed: self.learnerActed) {
                    self.teachAdvanced = why
                    self.endAnswerWait(with: nil)
                    return
                }
            }
        }
        let reply = await awaitAnswer(.teach, timeout: Self.teachTimeout)
        watcher.cancel()
        // The takeover watch fired once for this step; it watches again for the next.
        if learnerActed { onResume?() }
        turn.marks = []
        annotator?.hideMarks()
        trail.end(number: n, failure: nil)
        onTrail?(trail)
        if isCancelled { return nil }
        if let why = teachAdvanced {
            teachWalk.apply(.learnerDid)
            return ToolResult(id: id, text: why == .expected ? Self.teachExpected : Self.teachLearner)
        }
        guard let said = reply?.trimmingCharacters(in: .whitespacesAndNewlines), !said.isEmpty else { return nil }
        let control = TeachControl.parse(said)
        if let control { teachWalk.apply(.control(control)) }
        switch control {
        case .next?: return ToolResult(id: id, text: Self.teachNext)
        case .skip?: return ToolResult(id: id, text: Self.teachSkipped)
        case .stop?:
            cancel()
            return nil
        case .doIt?:
            guard let action = step.doIt else { return ToolResult(id: id, text: Self.teachNoDoIt, isError: true) }
            // The one way teach mode acts: the step the user asked for, through every guard a task step goes through.
            await runAct(id, [action], step.doItExpect, turn: turn, goal: goal, mode: mode)
            let ran = turn.results[id] ?? ToolResult(id: id, text: ToolResult.notRun, isError: true)
            return ToolResult(id: id, text: "the user asked you to do this step; " + ran.text, isError: ran.isError, data: ran.data)
        case nil:
            taskAnswers.append(said)
            return ToolResult(id: id, text: Self.teachSaid, answer: said)
        }
    }
}
