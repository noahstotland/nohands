import Testing
import Foundation
import NoHandsCore
@testable import NoHandsMac

/// A stub skill: records the calls that reached it. Used only by tests.
@MainActor final class StubSkill: SkillExecuting {
    let skill: String
    let grants: [SkillGrant]
    let result: SkillResult
    /// What it says the call touches (`effect(of:)`).
    let stated: SkillEffect?
    var ran: [SkillCall] = []
    init(_ skill: String, grants: [SkillGrant] = [], result: SkillResult = .done("done"), stated: SkillEffect? = nil) {
        self.skill = skill; self.grants = grants; self.result = result; self.stated = stated
    }
    func run(_ cleared: ClearedSkillCall) async -> SkillResult { ran.append(cleared.call); return result }
    func effect(of call: SkillCall) -> SkillEffect? { stated }
}

@MainActor final class FakeGrants: GrantChecking {
    var statuses: [SkillGrant: GrantStatus]
    var afterRequest: GrantStatus
    var requested: [SkillGrant] = []
    init(_ statuses: [SkillGrant: GrantStatus] = [:], afterRequest: GrantStatus = .denied) {
        self.statuses = statuses; self.afterRequest = afterRequest
    }
    func status(_ grant: SkillGrant) -> GrantStatus { statuses[grant] ?? .granted }
    func request(_ grant: SkillGrant) async -> GrantStatus { requested.append(grant); return afterRequest }
}

@MainActor final class FakeConsent: SkillConsent {
    var yes: Bool
    var draftAnswer: DraftAnswer
    var asked: [String] = []
    init(yes: Bool = true, draft: DraftAnswer = .cancel) { self.yes = yes; self.draftAnswer = draft }
    func confirm(what: String) async -> Bool { asked.append("yes? \(what)"); return yes }
    func presentDraft(_ draft: SkillDraft, sendAfter: Duration?) async -> DraftAnswer { asked.append("draft: \(draft.text)"); return draftAnswer }
}

private let erase = SkillDefinition("test.erase", .deletes, "erase a test thing", fields: [SkillField("name", required: true, "")])

private func call(_ json: String) -> SkillCall {
    try! SkillCall.decode(try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any], catalog: SkillCatalog.all + [erase])
}

@MainActor @Test func aSkillRunsOnlyAfterItsGuardGrantsAndConsent() async {
    let open = call(#"{"skill":"app.open","fields":{"app":"Notes"}}"#)
    let send = call(#"{"skill":"messages.send","fields":{"recipient":"emily","body":"i am late","wording":"reported"}}"#)
    let wipe = call(#"{"skill":"test.erase","fields":{"name":"x"}}"#)
    let forged = try! JSONDecoder().decode(SkillCall.self, from: Data(#"{"name":"app.open","fields":{}}"#.utf8))
    let automation = SkillGrant.automation(app: "Messages")
    // (name, call, grants, grant status, consent, what ran (body text, or "" for no body), the result line, what was asked)
    let rows: [(String, SkillCall, [SkillGrant], [SkillGrant: GrantStatus], FakeConsent?, String?, String, [String])] = [
        ("class none runs", open, [], [:], nil, "", "done", []),
        ("draft sent with the edited text", send, [automation], [:], FakeConsent(draft: .send(finalText: "I'm running late")),
         "I'm running late", "done", ["draft: i am late"]),
        ("draft cancelled", send, [], [:], FakeConsent(draft: .cancel), nil, SkillRunner.notSentLine, ["draft: i am late"]),
        ("draft sent empty", send, [], [:], FakeConsent(draft: .send(finalText: " ")), nil, SkillRunner.notSentLine, ["draft: i am late"]),
        ("no one to ask", send, [], [:], nil, nil, SkillRunner.cannotAskLine, []),
        ("deletes, yes", wipe, [], [:], FakeConsent(yes: true), "", "done", ["yes? erase a test thing"]),
        ("deletes, no", wipe, [], [:], FakeConsent(yes: false), nil, "stopped: erase a test thing not confirmed", ["yes? erase a test thing"]),
        ("grant denied: nothing asked", send, [automation], [automation: .denied], FakeConsent(draft: .send(finalText: "x")), nil,
         "allow NoHands to control Messages: say open automation settings", []),
        ("grant never asked, then given", open, [.contacts], [.contacts: .notAsked], nil, "", "done", []),
        ("forged call refused", forged, [], [:], FakeConsent(), nil, "app.open needs app", []),
    ]
    for (name, c, needs, statuses, consent, ran, line, asked) in rows {
        let stub = StubSkill(c.name, grants: needs)
        let grants = FakeGrants(statuses, afterRequest: .granted)
        let runner = SkillRunner(registry: SkillRegistry([stub]), grants: grants, catalog: SkillCatalog.all + [erase])
        let result = await runner.run(c, consent: consent)
        #expect(result.line == line, "\(name)")
        #expect(stub.ran.map { $0.text("body") ?? "" } == (ran.map { [$0] } ?? []), "\(name)")
        #expect((consent?.asked ?? []) == asked, "\(name)")
    }
    // No executor for the skill: nothing runs, and the line says so.
    #expect(await SkillRunner(registry: SkillRegistry([]), grants: FakeGrants()).run(open, consent: nil) == .failed(SkillRunner.unavailableLine))
}

@MainActor @Test func aModelsSkillActionGoesThroughTheRunnerAndStopsOnCancel() async throws {
    let step = try IntentDecoder.step(fromPayloadText:
        #"{"intent":"read","status":"done","actions":[{"kind":"skill","skill":"messages.read_thread","fields":{"recipient":"emily"}}]}"#)
    let stub = StubSkill("messages.read_thread", result: .value(.turns([SkillTurn(speaker: "Emily", text: "see you friday")]), line: "read 1"))
    func executor() -> ActionExecutor {
        ActionExecutor(input: FakeInput(), ax: FakeElements(), overlay: FakeOverlay(), config: AppConfig(), audio: FakeAudio(),
                       skills: SkillRunner(registry: SkillRegistry([stub]), grants: FakeGrants()))
    }
    let x = executor()
    #expect(await x.execute(step.actions) == nil)
    #expect(stub.ran.count == 1 && x.takeReadings() == ["messages.read_thread: read 1 | Emily: see you friday"])
    #expect(x.takeSkillResults().map(\.skill) == ["messages.read_thread"])
    // A stopped task runs no skill.
    let y = executor()
    let task = Task { @MainActor in
        withUnsafeCurrentTask { $0?.cancel() }
        return await y.execute(step.actions)
    }
    #expect(await task.value == ActionExecutor.cancelled && stub.ran.count == 1)
}

/// In a bench run every skill call meets the scenario's sink gate before grants, consent or the executor: only the
/// user's own address and the scratch calendar, and a call that cannot say where it writes is refused.
@MainActor @Test func aBenchRunRefusesEverySkillCallOutsideItsSink() async {
    let own = "me@example.com"
    let settings = SinkSettings(ownAddress: own)
    func spec(_ needs: [String], _ sink: ScenarioSink) -> AssistantSpec {
        AssistantSpec(kind: .compose, needs: needs, sink: sink, result: AssistantResult(from: .sink))
    }
    let messages = spec(["messages.send", "mail.send_draft"], .messages("self"))
    let calendar = spec(["calendar.create"], .calendar("scratch"))
    let send = call(#"{"skill":"messages.send","fields":{"recipient":"me@example.com","body":"hi","wording":"literal"}}"#)
    let mail = call(#"{"skill":"mail.send_draft"}"#)
    let event = call(#"{"skill":"calendar.create","fields":{"title":"lunch"}}"#)
    let open = call(#"{"skill":"app.open","fields":{"app":"Notes"}}"#)
    // (name, scenario, call, what the executor states, runs)
    let rows: [(String, AssistantSpec?, SkillCall, SkillEffect?, Bool)] = [
        ("send to own address", messages, send, SkillEffect(skill: "messages.send", address: "ME@example.com"), true),
        ("send to anyone else", messages, send, SkillEffect(skill: "messages.send", address: "emily@example.com"), false),
        ("send with no target", messages, send, nil, false),
        ("mail send", messages, mail, SkillEffect(skill: "mail.send_draft", address: own), false),
        ("scratch calendar", calendar, event, SkillEffect(skill: "calendar.create", container: "NoHands Bench"), true),
        ("real calendar", calendar, event, SkillEffect(skill: "calendar.create", container: "Work"), false),
        ("calendar with no target", calendar, event, nil, false),
        ("scenario with no assistant block", nil, open, SkillEffect(skill: "app.open"), false),
    ]
    for (name, scenario, c, stated, runs) in rows {
        let stub = StubSkill(c.name, stated: stated)
        let consent = FakeConsent(yes: true, draft: .send(finalText: "hi"))
        let runner = SkillRunner(registry: SkillRegistry([stub]), grants: FakeGrants(),
                                 bench: BenchSinkGate(spec: scenario, settings: settings))
        let result = await runner.run(c, consent: consent)
        #expect(stub.ran.count == (runs ? 1 : 0), "\(name): \(result.line)")
        // A refused call asks the user nothing.
        if !runs { #expect(consent.asked.isEmpty, "\(name)") }
    }
}

/// A bench run with no sink settings writes only to the default scratch containers, never the user's own.
@MainActor @Test func aBenchRunWithNoSinkSettingsUsesTheScratchNames() {
    let registry = SkillRegistry.bench(sinks: nil)
    let calls = [#"{"skill":"calendar.create","fields":{"title":"lunch"}}"#, #"{"skill":"reminders.create","fields":{"title":"milk"}}"#,
                 #"{"skill":"notes.create","fields":{"body":"hi","wording":"literal"}}"#].map(call)
    for c in calls {
        #expect(registry.executor(for: c.name)?.effect(of: c)?.container == SinkSettings.defaultScratch, "\(c.name)")
    }
}
