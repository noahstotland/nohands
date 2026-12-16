import Foundation
import NoHandsCore

/// The task loop answers a skill's questions on the draft card (plan C4): a draft shows there with its countdown and
/// voice edits, and a question waits there for a spoken yes. "stop" cancels the task, which closes the card unsent.
/// A draft or question the user did not take ends the task, as a guarded button does.
extension TaskRunner: SkillConsent {
    static let unnamedDraftLine = "draft to someone you didn't name: say send it, or stop"

    public func confirm(what: String) async -> Bool {
        onStatus?(.running("say yes to \(what)"))   // the card speaks the question (`DraftCardConsent.onAsk`)
        let yes = isCancelled ? false : await executor.draftCard.confirm(what: what)
        let taken = yes && !isCancelled
        if !taken { skillDeclined = true }
        return taken
    }

    public func presentDraft(_ draft: SkillDraft, sendAfter: Duration?) async -> DraftAnswer {
        // A model step picked the recipient from what it read (H1): one the goal does not name gets no countdown. A
        // recipient the agent harness resolved in code from the user's words is named; the card shows the contact.
        let resolved = resolvedRecipients.values.first { $0.address == draft.recipient }
        let named = resolved != nil || UserWords.names(draft.recipient ?? "", in: runGoal)
        var shown = draft
        if let resolved { shown.recipient = resolved.contact?.label ?? resolved.address }
        onStatus?(.running(named ? "draft: say send it, a change, or stop" : Self.unnamedDraftLine))
        let answer: DraftAnswer = isCancelled ? .cancel
            : await executor.draftCard.presentDraft(shown, sendAfter: named ? sendAfter : nil)
        guard case .send = answer, !isCancelled else {
            skillDeclined = true
            return .cancel
        }
        return answer
    }
}

/// The agent harness's recipients (plan A2): the local path's rule, in the task loop. Only the user's words pick who a
/// message goes to (H1); `RecipientStep` then makes them one contact and one handle, asking "which one" aloud.
extension TaskRunner {
    func resolveRecipient(_ call: SkillCall, said goal: String) async -> Result<SkillCall, ActionFailure> {
        let words = call.text("recipient") ?? ""
        let said = ([goal] + taskAnswers).joined(separator: ". ")
        guard UserWords.names(words, in: said) else { return .failure(ActionFailure(Writer.unsaidRecipientLine)) }
        guard let service = RecipientService(skill: call.name) else { return .failure(ActionFailure(SkillRunner.unavailableLine)) }
        let key = service.rawValue + " " + words.lowercased().trimmingCharacters(in: .whitespaces)
        if let known = resolvedRecipients[key] { return .success(known.apply(to: call)) }
        let step = RecipientStep(skills: executor.skills, memory: memory,
                                 ask: { [weak self] line in await self?.askAboutRecipient(line) },
                                 onProgress: { [weak self] line in self?.onStatus?(.running(line)) })
        switch await step.resolve(words: words, service: service) {
        case .resolved(let r):
            resolvedRecipients[key] = r
            return .success(r.apply(to: call))
        case .notFound(let line), .failed(let line): return .failure(ActionFailure(line))
        case .cancelled: return .failure(ActionFailure(SkillRunner.notSentLine))
        case .stopped: return .failure(ActionFailure(ActionExecutor.cancelled))
        }
    }

    /// "Which Emily?" aloud and on the row; the answer counts as the user's words for the rest of the task.
    private func askAboutRecipient(_ line: String) async -> String? {
        if isCancelled { return nil }
        onStatus?(.running("? " + Self.clipped(line, to: Self.questionLimit)))
        onPrompt?(.question(line))
        let reply = await awaitAnswer(.question, timeout: Self.answerTimeout)
        guard !isCancelled, let said = reply?.trimmingCharacters(in: .whitespacesAndNewlines), !said.isEmpty else { return nil }
        taskAnswers.append(said)
        return said
    }
}
