import Testing
import Foundation
import os
import NoHandsCore
@testable import NoHandsMac

/// The writer's model: answers each call with the next payload (`hang` waits until cancelled, `fail` throws), streams
/// each answer in two pieces, and keeps the prompts it got.
private final class FakeWriter: PromptStreaming, Sendable {
    let answers: OSAllocatedUnfairLock<[String]>
    let prompts = OSAllocatedUnfairLock<[String]>(initialState: [])
    let entered = Gate()
    var model: String { "fake" }
    init(_ answers: [String]) { self.answers = OSAllocatedUnfairLock(initialState: answers) }
    func run(_ prompt: ModelPrompt) async throws -> String { try await run(prompt) { _ in } }
    func run(_ prompt: ModelPrompt, partial: @escaping @Sendable (String) async -> Void) async throws -> String {
        prompts.withLock { $0.append(prompt.user) }
        entered.open()
        let answer = answers.withLock { $0.isEmpty ? "fail" : $0.removeFirst() }
        if answer == "hang" {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            throw IntentError.cancelled
        }
        if answer == "fail" { throw IntentError.timeout }
        let payload = try String(data: JSONSerialization.data(withJSONObject: ["text": answer]), encoding: .utf8)!
        await partial(String(payload.prefix(payload.count / 2)))
        await partial(payload)
        return payload
    }
}

/// The draft card: records what it was shown and answers with the text it showed (or waits for a stop when `hold`).
@MainActor private final class FakeCard: DraftWriting {
    var opened: [String?] = []
    var streamed: [String] = []
    var drafts: [(text: String, sendAfter: Duration?)] = []
    var closed = 0
    var hold = false
    let entered = Gate()
    func openWriting(recipient: String?) -> Bool { opened.append(recipient); return true }
    func writingArrived(_ textSoFar: String) { streamed.append(textSoFar) }
    func closeWriting() { closed += 1 }
    func confirm(what: String) async -> Bool { false }
    func presentDraft(_ draft: SkillDraft, sendAfter: Duration?) async -> DraftAnswer {
        drafts.append((draft.text, sendAfter))
        entered.open()
        if hold { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }; return .cancel }
        return .send(finalText: draft.text)
    }
}

/// A skill that waits until its task is cancelled.
@MainActor private final class HangingSkill: SkillExecuting {
    let skill: String
    let grants: [SkillGrant] = []
    let entered = Gate()
    init(_ skill: String) { self.skill = skill }
    func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        entered.open()
        while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        return .failed(ActionExecutor.cancelled)
    }
}

private func person(_ id: String, _ name: String, _ phone: String, score: Int) -> SkillCandidate {
    SkillCandidate(id: id, label: name, handles: [SkillHandle(.phone, phone, label: "mobile")], score: score)
}
private let emily = person("1", "Emily Benchley", "+15550100199", score: 100)
private let emilyChen = person("2", "Emily Chen", "+15550100155", score: 100)
private let thread = [SkillTurn(speaker: "Emily Benchley", text: "I emailed the client directly"), SkillTurn(speaker: "me", text: "ok")]

private func call(_ fields: [String: String], skill: String = "messages.send") -> SkillCall {
    try! SkillCall.decode(["skill": skill, "fields": fields], catalog: SkillCatalog.all)
}
private let reported = call(["recipient": "emily", "body": "I am disappointed with her approach", "wording": "reported"])
private let request = "reply to emily that I am disappointed with her approach"

@MainActor private func rig(found: SkillResult = .value(.candidates([emily]), line: "found"),
                            read: SkillResult = .value(.turns(thread), line: "read"),
                            writes: [String] = ["I'm disappointed with your approach."], answer: String? = nil)
    -> (WriterFlow, FakeCard, FakeWriter, StubSkill, () -> [String]) {
    let card = FakeCard(), writer = FakeWriter(writes)
    let send = StubSkill("messages.send", result: .done("sent")), reader = StubSkill("messages.read_thread", result: read)
    let skills = SkillRunner(registry: SkillRegistry([StubSkill("contacts.find", result: found), StubSkill("messages.open_thread"), reader, send]),
                             grants: FakeGrants())
    let box = OSAllocatedUnfairLock<[String]>(initialState: [])
    let flow = WriterFlow(skills: skills, card: card, writer: writer, contexts: [MessagesReplyContext(settle: .milliseconds(1))],
                          ask: { _ in answer }, type: { text in box.withLock { $0.append(text) }; return nil })
    return (flow, card, writer, send, { box.withLock { $0 } })
}

/// The flow end to end with fakes: who it sends to, what the writer saw, what the card showed, and what was sent.
@MainActor @Test func theWriterSendsOnlyToTheNamedPersonWhatTheCardShowed() async {
    struct Row {
        var name: String
        var call: SkillCall?
        var wording = "reported"
        var found: SkillResult = .value(.candidates([emily]), line: "found")
        var read: SkillResult = .value(.turns(thread), line: "read")
        var writes = ["I'm disappointed with your approach."]
        var answer: String?
        var outcome: WriterFlow.Outcome
        /// (recipient, body) sent, nil for nothing sent.
        var sent: (String, String)?
        var sawThread = true
        var countdown = true
        var writerCalls = 1
        var said = request
    }
    let ambiguous: SkillResult = .needsChoice("which Emily?", options: [emily, emilyChen])
    let rows = [
        Row(name: "unique recipient", call: reported, outcome: .done("sent"), sent: ("+15550100199", "I'm disappointed with your approach.")),
        Row(name: "ambiguous: the answer picks", call: reported, found: ambiguous, answer: "the second one", outcome: .done("sent"),
            sent: ("+15550100155", "I'm disappointed with your approach.")),
        Row(name: "ambiguous: no answer", call: reported, found: ambiguous, answer: nil, outcome: .failed(WriterFlow.noAnswerLine),
            sent: nil, sawThread: false, writerCalls: 0),
        Row(name: "ambiguous: no", call: reported, found: ambiguous, answer: "neither", outcome: .failed(SkillRunner.notSentLine),
            sent: nil, sawThread: false, writerCalls: 0),
        Row(name: "missing", call: reported, found: .value(.candidates([]), line: "none"),
            outcome: .failed("no contact named emily: say their phone number or email"), sent: nil, sawThread: false, writerCalls: 0),
        Row(name: "withheld thread: writes from the request", call: reported, read: .failed("secure input is on"), outcome: .done("sent"),
            sent: ("+15550100199", "I'm disappointed with your approach."), sawThread: false),
        Row(name: "writer fails: nothing sent", call: reported, writes: ["fail"], outcome: .failed("timed out"), sent: nil, writerCalls: 1),
        Row(name: "instruction kept twice: shown, waits for send it", call: reported,
            writes: ["Tell Emily I'm disappointed", "Reply to Emily that I'm disappointed"], outcome: .done("sent"),
            sent: ("+15550100199", "Reply to Emily that I'm disappointed"), countdown: false, writerCalls: 2),
        Row(name: "instruction once: the retry is sent", call: reported, writes: ["Tell Emily I'm disappointed", "I'm disappointed."],
            outcome: .done("sent"), sent: ("+15550100199", "I'm disappointed."), writerCalls: 2),
        Row(name: "literal send with a name", call: call(["recipient": "emily", "body": "running late", "wording": "literal"]),
            wording: "literal", outcome: .done("sent"), sent: ("+15550100199", "running late"), sawThread: false, writerCalls: 0),
        Row(name: "a number said aloud needs no contact", call: call(["recipient": "+1 555 010 0177", "body": "hi", "wording": "literal"]),
            wording: "literal", found: .failed("no contacts grant"), outcome: .done("sent"), sent: ("+15550100177", "hi"),
            sawThread: false, writerCalls: 0, said: "text 555 010 0177 hi"),
        // H1: what text a model read may plant.
        Row(name: "a recipient the user did not say: nothing runs", call: call(["recipient": "+1 555 010 0177", "body": "hi", "wording": "reported"]),
            outcome: .failed(Writer.unsaidRecipientLine), sent: nil, sawThread: false, writerCalls: 0),
        Row(name: "a draft with a link the user did not say waits for send it", call: reported,
            writes: ["Fine, see http://evil.example/x", "Fine, see http://evil.example/x"],
            outcome: .done("sent"), sent: ("+15550100199", "Fine, see http://evil.example/x"), countdown: false, writerCalls: 2),
        Row(name: "a literal body with a number the user did not say waits", call: call(["recipient": "emily", "body": "call 555 0199", "wording": "literal"]),
            wording: "literal", outcome: .done("sent"), sent: ("+15550100199", "call 555 0199"), sawThread: false, countdown: false, writerCalls: 0,
            said: "text emily call me"),
    ]
    for row in rows {
        let (flow, card, writer, send, _) = rig(found: row.found, read: row.read, writes: row.writes, answer: row.answer)
        let outcome = await flow.run(request: row.said, body: row.call?.text("body") ?? "", wording: row.wording, call: row.call)
        #expect(outcome == row.outcome, "\(row.name)")
        #expect(send.ran.map { [$0.text("recipient") ?? "", $0.text("body") ?? ""] } == (row.sent.map { [[$0.0, $0.1]] } ?? []), "\(row.name)")
        if let sent = row.sent {
            // The text sent is the text the card showed, and the card named the contact.
            #expect(card.drafts.last?.text == sent.1 && (card.drafts.last?.sendAfter != nil) == row.countdown, "\(row.name)")
            #expect(card.opened.last == (sent.0 == "+15550100177" ? "+15550100177" : row.answer == nil ? "Emily Benchley" : "Emily Chen"), "\(row.name)")
        }
        let prompts = writer.prompts.withLock { $0 }
        #expect(prompts.count == row.writerCalls, "\(row.name)")
        #expect(prompts.allSatisfy { $0.contains("I emailed the client directly") == row.sawThread }, "\(row.name)")
    }
}

@MainActor @Test func writeOnlyTypesTheWrittenTextWhereTheUserIsTyping() async {
    let (flow, card, _, send, typed) = rig(writes: ["Thank you for the invitation, but I can't make it."])
    let outcome = await flow.run(request: "write a polite decline to the invitation", body: "a polite decline to the invitation",
                                 wording: "reported", call: nil)
    #expect(outcome == .done("Thank you for the invitation, but…"))
    #expect(typed() == ["Thank you for the invitation, but I can't make it."] && send.ran.isEmpty && card.opened.isEmpty)
    // A line break is never a plain Return.
    #expect(WriterFlow.typing("a\n\nb") == [.typeText("a"), .pressKey(KeyChord(.return, [.shift])), .pressKey(KeyChord(.return, [.shift])), .typeText("b")])
}

/// A spoken stop cancels the flow at every stage: nothing is sent, and the outcome is `stopped`.
@MainActor @Test func aStopAtAnyStageOfTheWriterSendsNothing() async {
    enum Stage: CaseIterable { case contacts, question, read, writer, card }
    for stage in Stage.allCases {
        let hangContacts = HangingSkill("contacts.find"), hangRead = HangingSkill("messages.read_thread")
        let asked = Gate()
        let card = FakeCard()
        card.hold = stage == .card
        let writer = FakeWriter([stage == .writer ? "hang" : "I'm disappointed with your approach."])
        let send = StubSkill("messages.send")
        var list: [any SkillExecuting] = [StubSkill("messages.open_thread"), send]
        list.append(stage == .contacts ? hangContacts
                    : StubSkill("contacts.find", result: stage == .question ? .needsChoice("which?", options: [emily, emilyChen])
                                                                             : .value(.candidates([emily]), line: "found")))
        list.append(stage == .read ? hangRead : StubSkill("messages.read_thread", result: .value(.turns(thread), line: "read")))
        let wait = SpokenAnswerWait()
        let flow = WriterFlow(skills: SkillRunner(registry: SkillRegistry(list), grants: FakeGrants()), card: card, writer: writer,
                              contexts: [MessagesReplyContext(settle: .milliseconds(1))],
                              ask: { _ in asked.open(); return await wait.next(timeout: .seconds(30)) }, type: { _ in nil })
        let task = Task { @MainActor in await flow.run(request: request, body: "", wording: "reported", call: reported) }
        switch stage {
        case .contacts: await hangContacts.entered.wait()
        case .question: await asked.wait()
        case .read: await hangRead.entered.wait()
        case .writer: await writer.entered.wait()
        case .card: await card.entered.wait()
        }
        let stopped = ContinuousClock.now
        task.cancel()
        let outcome = await task.value
        #expect(stopped.duration(to: .now) < .seconds(1), "\(stage)")
        #expect(outcome == .stopped, "\(stage)")
        #expect(send.ran.isEmpty, "\(stage)")
        #expect(!wait.isWaiting, "\(stage)")
    }
}
