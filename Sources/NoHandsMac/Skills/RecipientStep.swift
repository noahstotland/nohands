import Foundation
import NoHandsCore

/// The one place a spoken person becomes one contact (plan C2's rule, used by L3's writer and C6's answers): a handle
/// said aloud needs no lookup; otherwise `contacts.find`, then `RecipientResolution`, and a question to the user when it
/// asks. Never a contact the user did not name. A send needs one handle; a read (`contactOnly`) needs only the contact.
/// With local memory (plan S9), "my boss" that nothing matches asks who that is and keeps the answer, and a choice
/// among contacts is offered to "remember that".
@MainActor public struct RecipientStep {
    public enum Outcome: Equatable, Sendable {
        case resolved(ResolvedRecipient)
        /// No contact fits, the one named has no usable handle, or the lookup could not run (no Contacts grant); the
        /// line says what to do. A read goes on with the words as spoken.
        case notFound(String)
        /// A question went unanswered.
        case failed(String)
        /// The user said no to the question.
        case cancelled
        case stopped
    }

    public static let noAnswerLine = "no answer: say it again"
    /// Questions asked about one recipient before giving up.
    static let maxQuestions = 3

    let skills: SkillRunner
    /// Local memory; nil: nothing is asked about a relation, read or kept.
    let memory: (any MemoryKeeping)?
    /// Puts a question to the user and waits for the spoken answer; nil on a stop or no answer.
    let ask: @MainActor (String) async -> String?
    let onProgress: @MainActor (String) -> Void

    public init(skills: SkillRunner, memory: (any MemoryKeeping)? = nil, ask: @escaping @MainActor (String) async -> String?,
                onProgress: @escaping @MainActor (String) -> Void = { _ in }) {
        self.skills = skills; self.memory = memory; self.ask = ask; self.onProgress = onProgress
    }

    public func resolve(words: String, service: RecipientService, contactOnly: Bool = false) async -> Outcome {
        var outcome = RecipientResolution.resolve(words: words, candidates: [], service: service, contactOnly: contactOnly)
        if case .notFound = outcome, !words.trimmingCharacters(in: .whitespaces).isEmpty {
            switch await find(words, service: service, contactOnly: contactOnly) {
            case .resolved(let next): outcome = next
            case .notFound(let line): return .notFound(line)
            case .stopped: return .stopped
            }
        }
        var asked = 0
        // "my boss" that no contact or memory matches: ask who, and keep the answer (plan S9).
        var relation: String?
        if case .notFound = outcome, memory != nil, let r = MemoryOffer.relation(words) {
            asked += 1
            let question = MemoryOffer.question(r)
            onProgress(question)
            let answer = await ask(question)
            if Task.isCancelled { return .stopped }
            guard let answer, !StopWords.isStop(answer) else { return .failed(Self.noAnswerLine) }
            relation = r
            switch await find(answer, service: service, contactOnly: contactOnly) {
            case .resolved(let next): outcome = next
            case .notFound(let line): return .notFound(line)
            case .stopped: return .stopped
            }
        }
        var chose = false
        while true {
            switch outcome {
            case .resolved(let r):
                if let name = r.contact?.label {
                    if let relation, let edit = MemoryOffer.answered(relation, name: name), let line = memory?.keep(edit) {
                        onProgress(line)
                    } else if chose {
                        memory?.offer(MemoryOffer.choice(said: words, name: name))
                    }
                }
                return .resolved(r)
            case .notFound(let line): return .notFound(line)
            case .ask(let question):
                // A choice among contacts (not among one contact's handles) may be kept with "remember that".
                if question.options.count == 1 || Set(question.options.map(\.id)).count > 1 { chose = true }
                var reply: RecipientQuestion.Reply = .retry
                while case .retry = reply {
                    guard asked < Self.maxQuestions else { return .failed(Self.noAnswerLine) }
                    asked += 1
                    onProgress(question.line)
                    let answer = await ask(question.line)
                    if Task.isCancelled { return .stopped }
                    guard let answer else { return .failed(Self.noAnswerLine) }
                    reply = question.reply(answer)
                }
                switch reply {
                case .outcome(let next): outcome = next
                case .cancel, .retry: return .cancelled
                }
            }
        }
    }

    private enum Found { case resolved(RecipientOutcome), notFound(String), stopped }

    /// `contacts.find` for `words`, then `RecipientResolution` over what it found. A lookup that could not run (no
    /// Contacts grant) is not found, with its line.
    private func find(_ words: String, service: RecipientService, contactOnly: Bool) async -> Found {
        onProgress(Writer.findingLine(words))
        let found = await skills.run(Writer.findContact(words), consent: nil)
        if Task.isCancelled { return .stopped }
        let candidates: [SkillCandidate]
        switch found {
        case .value(.candidates(let c), _), .needsChoice(_, let c): candidates = c
        case .failed(let line): return line == ActionExecutor.cancelled ? .stopped : .notFound(line)
        case .done, .value: candidates = []
        }
        return .resolved(RecipientResolution.resolve(words: words, candidates: candidates, service: service, contactOnly: contactOnly))
    }
}
