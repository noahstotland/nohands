import Foundation
import NoHandsCore

/// The task loop answers a skill's questions with the spoken yes it already uses for guarded buttons (plan S1). Until
/// C4's draft card exists, a draft is shown on the task's row and waits for a yes whatever its countdown: stricter
/// than the policy, never looser. "stop" cancels the task, which answers no.
extension TaskRunner: SkillConsent {
    public func confirm(what: String) async -> Bool {
        await askYes(what)
    }

    public func presentDraft(_ draft: SkillDraft, sendAfter: Duration?) async -> DraftAnswer {
        let to = draft.recipient.map { " to \(Self.clipped($0, to: 30))" } ?? ""
        let shown = "send\(to): \(Self.clipped(draft.text, to: Self.questionLimit))"
        return await askYes(shown) ? .send(finalText: draft.text) : .cancel
    }

    private func askYes(_ what: String) async -> Bool {
        onStatus?(.running("say yes to \(what)"))
        onPrompt?(.confirm(verb: what))
        let reply = await awaitAnswer(.confirm, timeout: Self.answerTimeout)
        let yes = !isCancelled && reply.map { ConfirmAnswer.isYes($0, attention: config.attentionGate) } == true
        if !yes { skillDeclined = true }
        return yes
    }
}
