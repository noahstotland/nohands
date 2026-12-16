import Foundation
import NoHandsCore

/// The draft card as the writer uses it: a `SkillConsent` it can open before the text is complete and stream into
/// (C4's seam). `DraftCardConsent` is the real one.
@MainActor public protocol DraftWriting: SkillConsent {
    @discardableResult func openWriting(recipient: String?) -> Bool
    func writingArrived(_ textSoFar: String)
    func closeWriting()
}

extension DraftCardConsent: DraftWriting {}

/// What the writer reads before it writes a reply through one sending skill (L3): the Messages thread for
/// `messages.send`; Mail (S3) adds the open message for its skill by conforming and joining `WriterFlow.contexts`.
/// Every read goes through `skills`, so the guard, the grants and the bench gate apply to it as to any call.
@MainActor public protocol ReplyContextSource {
    /// The sending skill this context is for (`messages.send`).
    var skill: String { get }
    /// The turns the writer should see, oldest first, `SkillTurn.me` for the user. Empty when nothing could be read
    /// (withheld, refused, the wrong thread, no thread): the writer then writes from the request alone. Ends soon after
    /// the task is cancelled.
    func turns(for call: SkillCall, recipient: ResolvedRecipient?, skills: SkillRunner) async -> [SkillTurn]
}

/// Messages: opens the recipient's thread by its handle, then reads it by the contact's name (`messages.read_thread`
/// matches the thread's title, which a phone number does not). Messages shows the thread a moment after the link
/// opens it, so the read waits `settle` and tries twice.
public struct MessagesReplyContext: ReplyContextSource {
    public let skill = "messages.send"
    var settle: Duration

    public init(settle: Duration = .milliseconds(400)) { self.settle = settle }

    public func turns(for call: SkillCall, recipient: ResolvedRecipient?, skills: SkillRunner) async -> [SkillTurn] {
        guard let recipient, case .done = await skills.run(Writer.openThread(recipient.address), consent: nil) else { return [] }
        let read = Writer.readThread(recipient.contact?.label ?? recipient.address)
        for _ in 0..<2 {
            try? await Task.sleep(for: settle)
            if Task.isCancelled { return [] }
            if case .value(.turns(let turns), _) = await skills.run(read, consent: nil), !turns.isEmpty { return turns }
        }
        return []
    }
}

/// Mail (S3): a reply drafts from the mail open in Mail, read through `mail.read_message` with the sender and subject
/// the user said, so a different open mail is refused and the reply is written from the request alone.
public struct MailReplyContext: ReplyContextSource {
    public let skill = "mail.draft_reply"

    public init() {}

    public func turns(for call: SkillCall, recipient: ResolvedRecipient?, skills: SkillRunner) async -> [SkillTurn] {
        let read = Writer.readMessage(from: call.text("recipient"), about: call.text("about"))
        if case .value(.turns(let turns), _) = await skills.run(read, consent: nil) { return turns }
        return []
    }
}

/// The writer's flow (plan L3), as code: resolve the recipient, read the context, write, show, send. The model only
/// writes the text; everything around it is fixed. It runs in the task slot, so a spoken stop cancels it at any stage.
@MainActor public final class WriterFlow {
    public enum Outcome: Equatable, Sendable {
        case done(String)
        case failed(String)
        case stopped
    }

    public static let readingLine = "reading the thread…"
    public static let writingLine = "writing…"
    public static let needsModelLine = "writing needs a model: set up the local model or add a Claude key"
    public static let writeFailedLine = "couldn't write that: say it again"
    public static let noAnswerLine = "no answer: say it again"
    /// Questions asked about one recipient before giving up.
    static let maxQuestions = 3

    let skills: SkillRunner
    let card: any DraftWriting
    let writer: (any PromptRunning)?
    let contexts: [String: any ReplyContextSource]
    /// Local memory (plan S9): a preferred service and the mail sign-off apply here, and the user's answer to "who is
    /// your boss?" is kept. Nil: nothing is read or kept.
    let memory: (any MemoryKeeping)?
    /// Puts a question to the user and waits for the spoken answer; nil on a stop or no answer.
    let ask: @MainActor (String) async -> String?
    /// Types text where the user is typing, through the executor's typing path; nil when it worked, else the line.
    let type: @MainActor (String) async -> String?
    /// What the row says while the flow works.
    public var onProgress: @MainActor (String) -> Void = { _ in }
    /// When each stage ended, for the dry-run's timings: `resolved`, `context`, `firstText`, `drafted`.
    public private(set) var marks: [(String, ContinuousClock.Instant)] = []

    public init(skills: SkillRunner, card: any DraftWriting, writer: (any PromptRunning)?,
                contexts: [any ReplyContextSource] = [MessagesReplyContext(), MailReplyContext()],
                memory: (any MemoryKeeping)? = nil,
                ask: @escaping @MainActor (String) async -> String?, type: @escaping @MainActor (String) async -> String?) {
        self.skills = skills; self.card = card; self.writer = writer; self.ask = ask; self.type = type; self.memory = memory
        var map: [String: any ReplyContextSource] = [:]
        for c in contexts where map[c.skill] == nil { map[c.skill] = c }
        self.contexts = map
    }

    /// `request` is what the user said (the writer's request); `body` and `wording` are the router's; `call` is the
    /// skill to run with the text in `body`, nil to type it where the user is typing (`write_only`).
    public func run(request: String, body: String, wording: String, call: SkillCall?) async -> Outcome {
        marks = []
        // "Tell Emily …" goes the way the user said Emily prefers; "text Emily …" names its own service.
        var call = call.map { memory?.book().preferringService($0, said: request) ?? $0 }
        var recipient: ResolvedRecipient?
        if let c = call, Writer.needsRecipient(c) {
            // Only the user's words pick who it goes to (H1): a recipient they did not say came from text a model read.
            guard UserWords.names(c.text("recipient") ?? "", in: request) else { return .failed(Writer.unsaidRecipientLine) }
            switch await resolve(c) {
            case .resolved(let r): recipient = r; call = r.apply(to: c)
            case .failed(let line): return .failed(line)
            case .stopped: return .stopped
            }
            mark("resolved")
        }
        if Task.isCancelled { return .stopped }
        guard wording == "reported" else {
            guard let call else { return finishTyping(await type(body), body) }
            // The user's own words; a link, address or number they did not say came from somewhere else (H1).
            return await send(call, text: body, recipient: recipient, written: UserWords.foreign(in: body, said: request).isEmpty)
        }
        var turns: [SkillTurn] = []
        if let call, let source = contexts[call.name] {
            onProgress(Self.readingLine)
            turns = await source.turns(for: call, recipient: recipient, skills: skills)
            if Task.isCancelled { return .stopped }
            mark("context")
        }
        guard let writer else { return .failed(Self.needsModelLine) }
        let sends = call.flatMap { SkillCatalog.named($0.name)?.consequence } == .sends
        let shownName = recipient.map { $0.contact?.label ?? $0.address } ?? call?.text("recipient")
        onProgress(Self.writingLine)
        if sends { card.openWriting(recipient: shownName) }
        let written = await write(request: request, recipient: shownName ?? "", turns: turns, writer: writer, stream: sends)
        mark("drafted")
        switch written {
        case .stopped: card.closeWriting(); return .stopped
        case .failed(let line): card.closeWriting(); return .failed(line)
        case .text(let text, let clean):
            guard let call else { return finishTyping(await type(text), text) }
            return await send(call, text: text, recipient: recipient, written: clean)
        }
    }

    // MARK: Recipient

    private enum Resolved { case resolved(ResolvedRecipient), failed(String), stopped }

    /// The spoken recipient to one contact and one handle: a handle said aloud needs no lookup; otherwise
    /// `contacts.find`, then `RecipientResolution`. A question goes to the user; never a contact they did not name.
    private func resolve(_ call: SkillCall) async -> Resolved {
        guard let service = RecipientService(skill: call.name) else { return .failed(SkillRunner.unavailableLine) }
        let words = call.text("recipient") ?? ""
        var outcome = RecipientResolution.resolve(words: words, candidates: [], service: service)
        if case .notFound = outcome, !words.trimmingCharacters(in: .whitespaces).isEmpty {
            switch await find(words, service: service) {
            case .resolved(let next): outcome = next
            case .failed(let line): return .failed(line)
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
            switch await find(answer, service: service) {
            case .resolved(let next): outcome = next
            case .failed(let line): return .failed(line)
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
            case .notFound(let line): return .failed(line)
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
                case .cancel, .retry: return .failed(SkillRunner.notSentLine)
                }
            }
        }
    }

    /// `contacts.find` for `words`, then `RecipientResolution` over what it found.
    private func find(_ words: String, service: RecipientService) async -> Found {
        onProgress(Writer.findingLine(words))
        let found = await skills.run(Writer.findContact(words), consent: nil)
        if Task.isCancelled { return .stopped }
        let candidates: [SkillCandidate]
        switch found {
        case .value(.candidates(let c), _), .needsChoice(_, let c): candidates = c
        case .failed(let line): return line == ActionExecutor.cancelled ? .stopped : .failed(line)
        case .done, .value: candidates = []
        }
        return .resolved(RecipientResolution.resolve(words: words, candidates: candidates, service: service))
    }

    private enum Found { case resolved(RecipientOutcome), failed(String), stopped }

    // MARK: Writing

    private enum Written: Equatable { case text(String, clean: Bool), failed(String), stopped }

    /// One writer call, retried once when its text is empty or starts with the instruction. Text that still fails is
    /// returned not `clean`: it is shown, and goes only on "send it".
    private func write(request: String, recipient: String, turns: [SkillTurn], writer: any PromptRunning,
                       stream: Bool) async -> Written {
        let prompt = Writer.prompt(request: request, recipient: recipient, turns: turns)
        var kept: String?
        for _ in 0..<2 {
            let payload: String
            do {
                if stream, let streaming = writer as? any PromptStreaming {
                    payload = try await streaming.run(prompt) { [weak self] soFar in
                        await self?.arrived(soFar)
                    }
                } else {
                    payload = try await writer.run(prompt)
                }
            } catch {
                if Task.isCancelled { return .stopped }
                if let e = error as? IntentError { return PipelineText.hud(for: e).map { .failed($0) } ?? .stopped }
                continue   // an answer that is not the schema's: the retry
            }
            if Task.isCancelled { return .stopped }
            let text = ((try? ComposeContract.text(payload)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if ComposeChecks.unsendable(text, recipient: recipient, said: request) == nil { return .text(text, clean: true) }
            if !text.isEmpty { kept = text }
        }
        return kept.map { .text($0, clean: false) } ?? .failed(Self.writeFailedLine)
    }

    private func arrived(_ soFar: String) {
        if !marks.contains(where: { $0.0 == "firstText" }) { mark("firstText") }
        if let text = PartialJSON.string("text", in: soFar) { card.writingArrived(text) }
    }

    // MARK: Sending and typing

    /// Runs the call with `text` in its body through `SkillRunner`: a `sends` skill shows the draft card (the open
    /// writing card takes the final text) and counts down; text that failed the checks waits for "send it".
    private func send(_ call: SkillCall, text: String, recipient: ResolvedRecipient?, written clean: Bool) async -> Outcome {
        let text = call.fields["body"] == nil ? text : memory?.book().signed(text, skill: call.name) ?? text
        let ready = call.fields["body"] == nil ? call : call.replacing("body", with: text)
        if SkillCatalog.named(call.name)?.consequence == .sends {
            // The card names the person, not the handle; it was opened while writing, else it opens now.
            card.openWriting(recipient: recipient.map { $0.contact?.label ?? $0.address })
            card.writingArrived(text)
        }
        let result = await skills.run(ready, consent: clean ? card : WaitForSendIt(card))
        card.closeWriting()
        if Task.isCancelled { return .stopped }
        switch result {
        case .done(let line), .value(_, let line): return .done(line)
        case .failed(let line) where line == ActionExecutor.cancelled: return .stopped
        case .failed(let line), .needsChoice(let line, _): return .failed(line)
        }
    }

    private func finishTyping(_ failure: String?, _ text: String) -> Outcome {
        if Task.isCancelled || failure == ActionExecutor.cancelled { return .stopped }
        if let failure { return .failed(failure) }
        let words = text.split(whereSeparator: \.isWhitespace)
        return .done(words.prefix(6).joined(separator: " ") + (words.count > 6 ? "…" : ""))
    }

    private func mark(_ stage: String) { marks.append((stage, .now)) }

    /// Line breaks in written text are Shift-Return, never a plain Return that would send or submit: the actions
    /// that type `text` where the user is typing.
    public static func typing(_ text: String) -> [Action] {
        var actions: [Action] = []
        for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if n > 0 { actions.append(.pressKey(KeyChord(.return, [.shift]))) }
            if !line.isEmpty { actions.append(.typeText(String(line))) }
        }
        return actions
    }
}

/// The card with no countdown: a draft that failed the writer's checks is shown and goes only on "send it".
@MainActor final class WaitForSendIt: SkillConsent {
    let card: any SkillConsent
    init(_ card: any SkillConsent) { self.card = card }
    func confirm(what: String) async -> Bool { await card.confirm(what: what) }
    func presentDraft(_ draft: SkillDraft, sendAfter: Duration?) async -> DraftAnswer {
        await card.presentDraft(draft, sendAfter: nil)
    }
}

/// One spoken answer awaited at a time: the pipeline hands the next utterance to `give` while `isWaiting`.
@MainActor public final class SpokenAnswerWait {
    private var wait: CheckedContinuation<String?, Never>?
    private var generation = 0

    public init() {}

    public var isWaiting: Bool { wait != nil }

    /// The next answer, or nil after `timeout` or when the task is cancelled (a spoken stop).
    public func next(timeout: Duration) async -> String? {
        finish(nil)
        generation += 1
        let gen = generation
        guard !Task.isCancelled else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
                wait = c
                Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    if self?.generation == gen { self?.finish(nil) }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in if self?.generation == gen { self?.finish(nil) } }
        }
    }

    /// The user's words; false when nothing is waiting.
    @discardableResult
    public func give(_ answer: String) -> Bool {
        guard wait != nil else { return false }
        finish(answer)
        return true
    }

    private func finish(_ answer: String?) {
        let w = wait
        wait = nil
        w?.resume(returning: answer)
    }
}
