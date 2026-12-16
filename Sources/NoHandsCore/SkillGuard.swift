import Foundation

/// How freely a skill of one consequence class runs (the `skillAutonomy` config key). `pays` and `deletes` are always `ask`.
public enum Autonomy: String, Sendable, CaseIterable, Equatable {
    /// Wait for the user: a spoken yes, or "send it" on a draft.
    case ask
    /// Show what will happen, and go ahead after a countdown unless the user says stop.
    case countdown
    /// Run at once (a draft still shows, with its countdown: see `SkillGuard`).
    case auto
}

/// The per-class policy `SkillGuard` reads. `safe` is the default; `AppConfig.skillPolicy` builds one from config.
public struct SkillPolicy: Sendable, Equatable {
    public var byClass: [Consequence: Autonomy]
    /// How long a countdown runs before it goes ahead (D1: 4 s).
    public var countdown: Duration

    public init(byClass: [Consequence: Autonomy], countdown: Duration = .seconds(4)) {
        self.byClass = byClass; self.countdown = countdown
    }

    public static let safe = SkillPolicy(byClass: [.none: .auto, .readsPrivate: .auto, .sends: .countdown, .deletes: .ask, .pays: .ask])

    /// The class's autonomy: `pays` and `deletes` are `ask` whatever the policy says; a class left out is `ask`.
    public func autonomy(_ c: Consequence) -> Autonomy {
        c == .pays || c == .deletes ? .ask : byClass[c] ?? .ask
    }
}

/// Text a skill is about to send, shown on the draft card (C4) before anything goes out.
public struct SkillDraft: Equatable, Sendable {
    public var skill: String
    /// The person as the user said it, when the skill has one.
    public var recipient: String?
    public var text: String
    /// The call's field the final text goes back into.
    public var field: String

    public init(skill: String, recipient: String?, text: String, field: String = "body") {
        self.skill = skill; self.recipient = recipient; self.text = text; self.field = field
    }
}

/// What the draft card answers: send, with the text as the user left it, or cancel ("stop" is a cancel).
public enum DraftAnswer: Equatable, Sendable {
    case send(finalText: String)
    case cancel
}

/// What must happen before a skill call runs. The caller must honour it; `SkillRunner.run` is the only caller.
public enum SkillDecision: Equatable, Sendable {
    case run
    /// Show the draft; send only on the card's answer. `sendAfter` nil waits for "send it"; else the card goes ahead
    /// after that long unless the user stops it.
    case showDraft(SkillDraft, sendAfter: Duration?)
    /// Wait for a spoken yes. `what` is the skill in plain words ("send a text message"), for "say yes to …".
    case confirm(what: String)
    /// Never run: the line says why.
    case refuse(String)
}

/// The guard for skills (plan section 5): it reads the skill's consequence class and the policy, never the words of
/// the request. The word-based guards (`IrreversibleGuard`, `ShortcutGuard`, `PointClickGuard`) stay for GUI actions.
///
/// - An invalid call (unknown skill, a field it lacks, a missing required field) is refused.
/// - A `sends` skill that carries text (a `body` field) always shows the draft first, whatever the policy: the text
///   may be the model's. `ask` waits for "send it"; `countdown` and `auto` go ahead after the countdown.
/// - `auto` skips a wait, never the showing: a `sends` skill with no draft to show runs at once only when it carries no
///   text (`textFreeSends`). Any other (`mail.send_draft`, whose draft the model may have written) waits for a yes.
/// - Otherwise `auto` runs, and `ask` or `countdown` (nothing to count down over) wait for a spoken yes.
/// - `pays` and `deletes` always wait for a spoken yes.
public enum SkillGuard {
    /// `sends` skills that put no text in front of anyone, so `auto` may run them at once. A new `sends` skill without a
    /// `body` waits for a yes until it is listed here.
    public static let textFreeSends: Set<String> = ["calendar.move"]

    public static func decide(_ call: SkillCall, policy: SkillPolicy = .safe,
                              catalog: [SkillDefinition] = SkillCatalog.all) -> SkillDecision {
        let skill: SkillDefinition
        do { skill = try call.checked(catalog: catalog) } catch { return .refuse(error.reason) }
        let autonomy = policy.autonomy(skill.consequence)
        if skill.consequence == .sends, let field = skill.field("body") {
            let draft = SkillDraft(skill: skill.name, recipient: call.text("recipient"), text: call.text(field.name) ?? "",
                                   field: field.name)
            return .showDraft(draft, sendAfter: autonomy == .ask ? nil : policy.countdown)
        }
        let runsAtOnce = autonomy == .auto && (skill.consequence != .sends || textFreeSends.contains(skill.name))
        return runsAtOnce ? .run : .confirm(what: skill.about)
    }
}
