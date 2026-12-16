import Foundation
import NoHandsCore

/// A skill call that passed `SkillGuard`, its grants and the user's consent. Only `SkillRunner.run` can make one (the
/// initializer is private to this file), so an executor's `run` cannot be reached any other way: there is no path
/// where a skill runs without passing the guard.
public struct ClearedSkillCall: Sendable {
    public let call: SkillCall
    /// Where an adapted skill runs its action (`ActionSkill`): the executor that owns the runner. Nil outside one.
    public let actions: (any SkillActionRunning)?
    fileprivate init(_ call: SkillCall, actions: (any SkillActionRunning)? = nil) { self.call = call; self.actions = actions }
}

/// Runs one skill (plan S1). One executor per catalog name; it declares the grants it needs, and `SkillRunner` checks
/// them before `run`. `run` should end soon after its task is cancelled (a spoken stop) and return `.failed` then.
@MainActor public protocol SkillExecuting {
    /// The catalog name it runs (`messages.send`).
    var skill: String { get }
    var grants: [SkillGrant] { get }
    func run(_ cleared: ClearedSkillCall) async -> SkillResult
    /// What `call` will touch, resolved: the address it sends to, the calendar, list or folder it reads or writes. Nil
    /// when the executor cannot say; a bench run then refuses a call that sends or writes (`BenchSinkGate`).
    func effect(of call: SkillCall) -> SkillEffect?
    /// The yes line for this call when the executor can say more than the skill's plain words ("move Dentist to
    /// Fri, Dec 18 4:00 PM and update its 2 invitees"); nil keeps the plain words.
    func confirmation(of call: SkillCall) -> String?
    /// Called by `SkillRunner` after the guard, the bench gate and the grants, before any consent: code's own look at
    /// the call with the user's words (`said`, nil when none reached it). It may fill a field by code (the exact
    /// installed name), ask for a yes the guard would not, or stop the call. It cannot loosen the guard: the runner
    /// keeps the guard's decision whenever that is stricter. Default: go ahead unchanged.
    func precheck(_ call: SkillCall, said: String?) async -> SkillPrecheck
}

extension SkillExecuting {
    public func effect(of call: SkillCall) -> SkillEffect? { nil }
    public func confirmation(of call: SkillCall) -> String? { nil }
    public func precheck(_ call: SkillCall, said: String?) async -> SkillPrecheck { .proceed(call) }
}

/// An executor's answer to `precheck`. A returned call must be the same skill and pass the catalog again.
public enum SkillPrecheck: Equatable, Sendable {
    /// Go ahead with this call (the same one, or with a field code resolved).
    case proceed(SkillCall)
    /// Go ahead only after a spoken yes to `what`, even when the guard would run it at once.
    case confirm(SkillCall, what: String)
    /// Run nothing: this is the result (not found, which one, failed).
    case stop(SkillResult)
}

/// Skill name to executor. A new skill adds its executor to `SkillRegistry.standard` (SkillRegistry+Standard.swift).
@MainActor public struct SkillRegistry {
    private let executors: [String: any SkillExecuting]

    /// A name given twice keeps the first.
    public init(_ list: [any SkillExecuting]) {
        var map: [String: any SkillExecuting] = [:]
        for e in list where map[e.skill] == nil { map[e.skill] = e }
        executors = map
    }

    public func executor(for skill: String) -> (any SkillExecuting)? { executors[skill] }
    public var names: [String] { executors.keys.sorted() }
}

/// Where the guard's questions go: the task loop answers them today (`TaskRunner+Skills.swift`); C4's draft card takes
/// over `presentDraft`. "stop" during either answers no or cancel.
@MainActor public protocol SkillConsent: AnyObject {
    /// Waits for a spoken yes to `what` (a skill's plain words, "send a text message"). False on no, silence or stop.
    func confirm(what: String) async -> Bool
    /// Shows the draft and waits: send with the final text, or cancel. `sendAfter` nil waits for "send it"; else the
    /// draft goes ahead after that long unless the user stops or edits it.
    func presentDraft(_ draft: SkillDraft, sendAfter: Duration?) async -> DraftAnswer
}

/// The macOS permissions, read without asking (`status`) and asked for (`request`, which may show the system prompt).
@MainActor public protocol GrantChecking {
    func status(_ grant: SkillGrant) -> GrantStatus
    func request(_ grant: SkillGrant) async -> GrantStatus
}

/// The one entry point every skill run goes through: guard, executor, grants, consent, then the executor.
@MainActor public final class SkillRunner {
    public static let unavailableLine = "NoHands can't do that yet"
    /// A call that needs a yes or a draft reached the runner with no one to ask. The draft card asks for a routed
    /// request and the task runner for a task, so this is left for a `.skill` action run on its own (a macro step, a
    /// replayed route): the same words said as their own request do get asked.
    public static let cannotAskLine = "that needs a yes: say it as its own request"
    public static let notSentLine = "not sent"
    public static func notConfirmedLine(_ what: String) -> String { "stopped: \(what) not confirmed" }

    let registry: SkillRegistry
    let grants: any GrantChecking
    let catalog: [SkillDefinition]
    /// From config (`AppConfig.skillPolicy`) when `ActionExecutor` makes the runner.
    public var policy: SkillPolicy
    /// Set for a `task-bench` run: every call passes it before grants, consent and the executor. Fixed for the runner's
    /// life, so a bench runner cannot drop it.
    public let bench: BenchSinkGate?
    /// The executor whose action path adapted skills run on (plan S6); `ActionExecutor` sets itself here.
    public weak var actions: (any SkillActionRunning)?

    public init(registry: SkillRegistry = .standard, grants: any GrantChecking = MacGrantChecker(),
                catalog: [SkillDefinition] = SkillCatalog.all, policy: SkillPolicy = .safe, bench: BenchSinkGate? = nil) {
        self.registry = registry; self.grants = grants; self.catalog = catalog; self.policy = policy; self.bench = bench
    }

    /// Runs `call` when the guard, the grants and `consent` allow it; otherwise says why in `.failed`. With no
    /// `consent` a call that needs a yes or a draft is refused. A cancelled task (stop, takeover) runs nothing.
    /// `said` is the user's own words for this call (the routed request, or the task's goal); nil when there are none
    /// (a macro, a spoken command). Only an executor's `precheck` reads it, and only to ask more, never less.
    public func run(_ call: SkillCall, consent: (any SkillConsent)?, said: String? = nil) async -> SkillResult {
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        var decision = SkillGuard.decide(call, policy: policy, catalog: catalog)
        if case .refuse(let why) = decision { return .failed(why) }
        guard let executor = registry.executor(for: call.name) else { return .failed(Self.unavailableLine) }
        if let bench, let why = bench.refusal(call, effect: executor.effect(of: call)) { return .failed(why) }
        for grant in executor.grants {
            var status = grants.status(grant)
            if status == .notAsked { status = await grants.request(grant) }
            if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
            if let line = AutomationAccess.missingLine(grant, status: status) { return .failed(line) }
        }
        var cleared = call
        let extraYes: String?
        switch await executor.precheck(call, said: said) {
        case .stop(let result): return result
        case .proceed(let next): cleared = next; extraYes = nil
        case .confirm(let next, let what): cleared = next; extraYes = what
        }
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        if cleared != call {
            // A resolved call is the same skill, checked again: the guard's decision for it is kept if stricter.
            guard cleared.name == call.name else { return .failed(Self.unavailableLine) }
            do { _ = try cleared.checked(catalog: catalog) } catch { return .failed(error.reason) }
            if let bench, let why = bench.refusal(cleared, effect: executor.effect(of: cleared)) { return .failed(why) }
        }
        if let extraYes, decision == .run { decision = .confirm(what: extraYes) }
        switch decision {
        case .run, .refuse: break
        case .confirm(let plain):
            guard let consent else { return .failed(Self.cannotAskLine) }
            let what = extraYes ?? executor.confirmation(of: cleared) ?? plain
            guard await consent.confirm(what: what) else { return .failed(Self.notConfirmedLine(extraYes ?? plain)) }
        case .showDraft(let draft, let after):
            guard let consent else { return .failed(Self.cannotAskLine) }
            guard case .send(let text) = await consent.presentDraft(draft, sendAfter: after),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failed(Self.notSentLine) }
            cleared = cleared.replacing(draft.field, with: text)
            do { _ = try cleared.checked(catalog: catalog) } catch { return .failed(error.reason) }
            if let bench, let why = bench.refusal(cleared, effect: executor.effect(of: cleared)) { return .failed(why) }
        }
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        return await executor.run(ClearedSkillCall(cleared, actions: actions))
    }
}
