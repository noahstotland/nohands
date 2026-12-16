import Foundation
import NoHandsCore

/// The task loop answers a skill's questions on the draft card (plan C4): a draft shows there with its countdown and
/// voice edits, and a question waits there for a spoken yes. "stop" cancels the task, which closes the card unsent.
/// A draft or question the user did not take ends the task, as a guarded button does.
extension TaskRunner: SkillConsent {
    public func confirm(what: String) async -> Bool {
        onStatus?(.running("say yes to \(what)"))
        onPrompt?(.confirm(verb: what))
        let yes = isCancelled ? false : await executor.draftCard.confirm(what: what)
        let taken = yes && !isCancelled
        if !taken { skillDeclined = true }
        return taken
    }

    public func presentDraft(_ draft: SkillDraft, sendAfter: Duration?) async -> DraftAnswer {
        onStatus?(.running("draft: say send it, a change, or stop"))
        let answer: DraftAnswer = isCancelled ? .cancel : await executor.draftCard.presentDraft(draft, sendAfter: sendAfter)
        guard case .send = answer, !isCancelled else {
            skillDeclined = true
            return .cancel
        }
        return answer
    }
}
