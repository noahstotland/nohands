import Foundation
import NoHandsCore

/// Answers on the local path (plan C6): what a routed skill's result becomes. A read asked as a question gets one model
/// call that sees the question and the data block and nothing else from the screen; a plain read shows its data; an
/// empty or withheld read is one honest line with no model call. The answer only ever reaches the panel and the
/// speaker: nothing here runs an action.
extension VoicePipeline {
    /// Runs the router's skill and, for a read, answers from it. Returns the row's status and whether the answer panel
    /// took the result (then the panel, not the row, speaks).
    func runRoutedSkill(_ routed: SkillCall, said: String, row: Int, text: String) async -> (PromptStatus, answered: Bool) {
        var call = routed
        if let line = AnswerQuestion.unsaidReader(call, said: said) { return (.failed(line), false) }
        // A read names a person as spoken: the contact's own name reads the right thread. The same recipient step as a
        // send, so an ambiguous name asks the same question. Nothing found (or no Contacts grant) keeps the words: the
        // thread reader still checks the open thread's title against them.
        if let (words, service) = AnswerQuestion.readRecipient(for: call) {
            let step = RecipientStep(skills: executor.skills, memory: memory, ask: { [weak self] line in await self?.askUser(line) },
                                     onProgress: { [weak self] line in self?.overlay.report(row, text: text, status: .running(line)) })
            switch await step.resolve(words: words, service: service, contactOnly: true) {
            case .resolved(let r): call = AnswerQuestion.resolvedRead(call, r)
            case .notFound: break
            case .failed(let line): return (.failed(line), false)
            case .cancelled: return (.done(PipelineText.cancelled), false)
            case .stopped: return (.stopped(PipelineText.stopped), false)
            }
        }
        if Task.isCancelled { return (.stopped(PipelineText.stopped), false) }
        let result = await executor.skills.run(call, consent: skillConsent, said: said)
        guard let step = AnswerStep.plan(said: said, call: call, result: result) else { return (Self.status(of: result), false) }
        switch step {
        case .tell(let line):
            return (.done(line), false)
        case .show(let data):
            return showAnswer(title: result.line, data)
        case .ask(let prompt):
            overlay.report(row, text: text, status: .running(PipelineText.answering))
            do {
                let answer = try AnswerPrompt.text(try await routerModel(config).run(prompt))
                if Task.isCancelled || !canExecute { return (.stopped(PipelineText.stopped), false) }
                return showAnswer(title: result.line, answer)
            } catch {
                if Task.isCancelled { return (.stopped(PipelineText.stopped), false) }
                let line = (error as? IntentError).flatMap(PipelineText.hud(for:)) ?? PipelineText.answerFailed
                return (.failed(line), false)
            }
        }
    }

    private func showAnswer(title: String, _ answer: String) -> (PromptStatus, answered: Bool) {
        if executor.answerPanel.show(title: title, answer: answer) { return (.done(AnswerPanelContent.rowLine), true) }
        // No panel (an overlay that cannot draw one): the row carries the start of the answer.
        return (.done(OverlayMath.hudText(answer, maxChars: 120) ?? AnswerPanelContent.rowLine), false)
    }

    static func status(of result: SkillResult) -> PromptStatus {
        switch result {
        case .done(let line), .value(_, let line): .done(line)
        case .failed(let line) where line == ActionExecutor.cancelled: .stopped(PipelineText.stopped)
        case .needsChoice(let line, _), .failed(let line): .failed(line)
        }
    }

    /// The panel heard words that close it ("close", "dismiss", a stop): used up here (true).
    func answerPanelHeard(_ text: String, trace: LatencyTrace, row: Int) -> Bool {
        guard executor.answerPanel.hear(text) else { return false }
        overlay.report(row, text: text, status: .done(PipelineText.answerClosed))
        PipelineLog.utterance(trace: trace, transcript: text, outcome: "answer panel", detail: "answer panel: closed")
        return true
    }

    /// An answer went up on the panel, from either backend: spoken when `speakAnswers` is on (a long one as a short
    /// line). Any speech of the user's cuts it off (`handle` cuts the speaker for every utterance).
    func answerShown(_ answer: String) {
        guard let line = AnswerSpeech.line(answer, enabled: config.speakAnswers) else { return }
        speak(line, kind: "answer", always: true)
    }
}
