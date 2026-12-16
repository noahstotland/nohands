import Foundation
import NoHandsCore
import NoHandsMac

/// `nohands-cli write-dry-run "<utterance>" --contacts <file> [--thread <file>] [--results <file>] [--model ID] [--app NAME] [--answer "<reply>"]`:
/// the real local router and the real writer flow (`WriterFlow`) on the local model, with Contacts and the Messages
/// thread read from fixture files. Prints the route, the resolved recipient, the draft and the timings. Sends nothing,
/// opens nothing, types nothing: Messages is a fake that refuses to send, and the draft card answers "cancel". A chain
/// (L4) runs too: its reads answer from `--results`, every other step prints the call it would make.
@MainActor func writerDryRun(_ rest: [String]) async throws -> Int32 {
    guard let utterance = rest.first else { usage() }
    var args = Array(rest.dropFirst())
    var contactsFile: String?, threadFile: String?, resultsFile: String?, model: String?, answer: String?, app = "Finder"
    while !args.isEmpty {
        let flag = args.removeFirst()
        guard !args.isEmpty else { usage() }
        let value = args.removeFirst()
        switch flag {
        case "--contacts": contactsFile = value
        case "--thread": threadFile = value
        case "--results": resultsFile = value
        case "--model": model = value
        case "--answer": answer = value
        case "--app": app = value
        default: usage()
        }
    }
    guard let contactsFile else { fail("error: --contacts <file> is required") }
    let people = try JSONDecoder().decode([DryContact].self, from: Data(contentsOf: URL(fileURLWithPath: contactsFile)))
    let thread = try threadFile.map { try JSONDecoder().decode(DryThread.self, from: Data(contentsOf: URL(fileURLWithPath: $0))) }
    let results = try resultsFile.map { try JSONDecoder().decode([String: DryResult].self, from: Data(contentsOf: URL(fileURLWithPath: $0))) } ?? [:]

    // Defaults only, never the user's config file: the local backend, so nothing leaves the Mac.
    var config = try AppConfig.load(from: nil, environment: [:])
    config.intentBackend = .local
    if let model { config.localModel = model }
    let card = DryCard()
    // Every other skill is a stub: a read answers from `--results`, anything else prints what it would do.
    let fixed: [any SkillExecuting] = [
        ContactsFind(reader: DryContacts(records: people.enumerated().map { $0.1.record(id: "c\($0.0)") })),
        MessagesOpenThread(app: DryMessages()),
        DryReadThread(thread: thread),
        DrySend(),
    ]
    let registry = SkillRegistry(fixed + SkillCatalog.all.map { DryStep(skill: $0.name, result: results[$0.name]) })
    let skills = SkillRunner(registry: registry, grants: DryGrants(), policy: config.skillPolicy)

    let speechEnd = ContinuousClock.now
    let request = RouterRequest(say: utterance, app: app, grammar: CommandGrammar(), frontmost: nil)
    var step = RouterStep.from(try request.decode(try await OllamaPromptRunner(config: config).run(request.prompt)))
    if step == .planChain {
        print("route    chain: planning")
        step = RouterStep.from(try request.decodePlan(try await OllamaPromptRunner(config: config).run(request.planPrompt)))
    }
    let routed = ContinuousClock.now
    print("model    \(config.resolvedLocalModel)")
    if case .runChain(let chain) = step {
        for (n, s) in chain.steps.enumerated() {
            let said = s.literal.strings.sorted { $0.key < $1.key }.map { "\($0.key)=\"\($0.value)\"" }
            let refs = s.references.sorted { $0.key < $1.key }.map { "\($0.key)=<step \($0.value)>" }
            print("step \(n + 1)   \(s.skill) \((said + refs).joined(separator: " "))")
        }
    } else {
        print("route    \(step)")
    }
    print("router   \(ms(speechEnd.duration(to: routed))) ms")
    let flow = WriterFlow(skills: skills, card: card, writer: PromptRunners.writer(config: config),
                          writing: config.writingInstructions,
                          ask: { line in print("asks     \(line)"); if let answer { print("answer   \(answer)") }; return answer },
                          type: { text in print("would type: \(text)"); return nil })
    let outcome: WriterFlow.Outcome
    switch step {
    case .runChain(let chain):
        let chainFlow = ChainFlow(skills: skills, card: card, filler: OllamaPromptRunner(config: config), writer: { flow },
                                  ask: { line in print("asks     \(line)"); if let answer { print("answer   \(answer)") }; return answer })
        outcome = await chainFlow.run(chain, request: utterance)
        print("chain    \(ms(speechEnd.duration(to: .now))) ms to the end")
    case .write(let body, let wording, let call):
        outcome = await flow.run(request: utterance, body: body, wording: wording, call: call)
    case .runSkill(let call) where Writer.needsRecipient(call):
        outcome = await flow.run(request: utterance, body: call.text("body") ?? "", wording: "literal", call: call)
    default:
        print("not a writer request: nothing else runs in a dry run")
        return 0
    }
    if let to = card.sentTo { print("recipient \(to.recipient ?? "?")") }
    for (stage, at) in flow.marks { print("\(stage.padding(toLength: 9, withPad: " ", startingAt: 0))+\(ms(speechEnd.duration(to: at))) ms") }
    if let shown = card.shownAt { print("shown    +\(ms(speechEnd.duration(to: shown))) ms (speech end to draft on the card)") }
    if let draft = card.sentTo {
        print("draft    \(draft.text)")
        print("countdown \(card.countdown.map { "\(ms($0)) ms" } ?? "none: waits for send it")")
    }
    print("outcome  \(outcome)")
    return 0
}

private struct DryContact: Decodable {
    var given: String
    var family: String?
    var nickname: String?
    var handles: [SkillHandle]
    func record(id: String) -> ContactRecord {
        ContactRecord(id: id, givenName: given, familyName: family ?? "", nickname: nickname ?? "", handles: handles)
    }
}

private struct DryThread: Decodable {
    var title: String
    var turns: [SkillTurn]
}

private struct DryContacts: ContactReading {
    let records: [ContactRecord]
    func contacts() async throws -> [ContactRecord] { records }
}

@MainActor private final class DryGrants: GrantChecking {
    func status(_ grant: SkillGrant) -> GrantStatus { .granted }
    func request(_ grant: SkillGrant) async -> GrantStatus { .granted }
}

@MainActor private final class DryMessages: MessagesApp {
    func send(_ text: String, to handle: String) async -> ChildResult { fatalError("a dry run never sends") }
    func openThread(_ handle: String) -> Bool { print("opens    thread with \(handle) (not really)"); return true }
}

/// `messages.read_thread` from the fixture, with the real skill's title check.
@MainActor private final class DryReadThread: SkillExecuting {
    let skill = "messages.read_thread"
    let grants: [SkillGrant] = []
    let thread: DryThread?
    init(thread: DryThread?) { self.thread = thread }
    func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let recipient = cleared.call.text("recipient") ?? ""
        guard let thread else { print("reads    no thread fixture"); return .failed(ThreadReader.notOpenLine(recipient)) }
        guard ThreadReader.isThread(thread.title, of: recipient) else {
            print("reads    refused: \(ThreadReader.wrongThreadLine(open: thread.title, recipient: recipient))")
            return .failed(ThreadReader.wrongThreadLine(open: thread.title, recipient: recipient))
        }
        let turns = ThreadReader.prepared(thread.turns, ThreadLimits()).turns
        print("reads    \(turns.count) messages with \(thread.title)")
        return .value(.turns(turns), line: ThreadReader.readLine(count: turns.count, title: thread.title))
    }
}

@MainActor private final class DrySend: SkillExecuting {
    let skill = "messages.send"
    let grants: [SkillGrant] = []
    func run(_ cleared: ClearedSkillCall) async -> SkillResult { .failed("dry run: not sent") }
}

/// The draft card, on the terminal: prints what arrives and answers every draft with cancel.
@MainActor private final class DryCard: DraftWriting {
    var sentTo: SkillDraft?
    var shownAt: ContinuousClock.Instant?
    var countdown: Duration?
    private var recipient: String?
    func openWriting(recipient: String?) -> Bool { self.recipient = recipient; return true }
    func writingArrived(_ textSoFar: String) {}
    func closeWriting() {}
    func confirm(what: String) async -> Bool { false }
    func presentDraft(_ draft: SkillDraft, sendAfter: Duration?) async -> DraftAnswer {
        shownAt = .now
        let to = [recipient, draft.recipient.map { "<\($0)>" }].compactMap { $0 }.joined(separator: " ")
        sentTo = SkillDraft(skill: draft.skill, recipient: to, text: draft.text, field: draft.field)
        countdown = sendAfter
        return .cancel
    }
}

/// One read's result for a chain dry run: `{"text": …}`, `{"list": […]}`, `{"turns": [{"speaker", "text"}]}`, or
/// `{"files": ["/path", …]}` for `files.find` (one file is found, several ask which).
private struct DryResult: Decodable {
    var text: String?
    var list: [String]?
    var turns: [SkillTurn]?
    var files: [String]?

    var result: SkillResult {
        if let files {
            let found = files.map { SkillCandidate(id: $0, label: ($0 as NSString).lastPathComponent) }
            return found.count == 1 ? .value(.candidates(found), line: "found \(found[0].label)") : .needsChoice(FileFind.whichLine, options: found)
        }
        if let turns { return .value(.turns(turns), line: "read \(turns.count) messages") }
        if let list { return .value(.list(list), line: "found \(list.count)") }
        return .value(.text(text ?? ""), line: "read")
    }
}

/// Any other skill in a dry run: a read answers from the fixture; a write prints the call and runs nothing.
@MainActor private final class DryStep: SkillExecuting {
    let skill: String
    let grants: [SkillGrant] = []
    let result: DryResult?
    init(skill: String, result: DryResult?) { self.skill = skill; self.result = result }
    func effect(of call: SkillCall) -> SkillEffect? { SkillEffect(skill: skill, container: "dry run") }
    func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let fields = cleared.call.strings.sorted { $0.key < $1.key }.map { "\($0.key)=\"\($0.value.prefix(120))\"" }.joined(separator: " ")
        if let result {
            print("reads    \(skill) \(fields)")
            return result.result
        }
        print("would run \(skill) \(fields)")
        return .done("dry run: \(skill) not run")
    }
}
