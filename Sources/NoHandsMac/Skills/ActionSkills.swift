import Foundation
import NoHandsCore

/// What an adapted skill's action did on the executor's path.
public enum SkillActionOutcome: Equatable, Sendable {
    case done
    /// A read: the tabs as a list, the page or the clipboard as text.
    case read(SkillData)
    case failed(String)
}

/// The executor's own action path, as adapted skills use it. `ActionExecutor` is the one implementation: `perform` runs
/// the action as a step's action runs (the bench fence, the focus check, the file guard, the address and search checks),
/// and a read returns its data instead of adding a reading.
@MainActor public protocol SkillActionRunning: AnyObject, Sendable {
    func perform(_ action: Action) async -> SkillActionOutcome
}

/// One executor for every skill that is a grammar action under another name (plan S6, `SkillActions.adapted`): it maps
/// the call with `SkillActions.adapt` and runs the action on the executor's path. Nothing is done twice: opening a file,
/// a site or an app, searching, reading tabs, the page or the clipboard, and setting the clipboard are the grammar's.
@MainActor public struct ActionSkill: SkillExecuting {
    public let skill: String
    public let grants: [SkillGrant]

    public init(_ skill: String, grants: [SkillGrant] = []) { self.skill = skill; self.grants = grants }

    /// The adapted skills and the grants each needs: Accessibility for whatever reads the screen or presses keys.
    public static var all: [ActionSkill] {
        let ax: [SkillGrant] = [.accessibility]
        return [
            ActionSkill("files.open"), ActionSkill("browser.open"), ActionSkill("browser.search", grants: ax),
            ActionSkill("browser.tab_list", grants: ax), ActionSkill("browser.page_text", grants: ax),
            ActionSkill("clipboard.read"), ActionSkill("clipboard.set"), ActionSkill("app.open"),
            ActionSkill("app.quit", grants: ax),
        ]
    }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let call = cleared.call
        guard let adapted = SkillActions.adapt(call) else { return .failed(SkillRunner.unavailableLine) }
        let action: Action
        switch adapted {
        case .failure(let refusal): return .failed(refusal.line)
        case .success(let a): action = a
        }
        guard let runner = cleared.actions else { return .failed(SkillRunner.unavailableLine) }
        switch await runner.perform(action) {
        case .done: return .done(SkillActions.doneLine(call))
        case .read(let data): return .value(data, line: SkillActions.readLine(call, data))
        case .failed(let line): return .failed(line)
        }
    }
}
