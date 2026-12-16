import Foundation
import NoHandsCore

/// A read or action that did not finish, with its HUD line.
struct ActionFailure: Error, Equatable {
    let line: String
    init(_ line: String) { self.line = line }
}

/// The action path adapted skills run on (plan S6). One implementation: a skill's action goes through `run`, the same
/// function a step's action goes through, and its read through the same function the read action uses.
extension ActionExecutor: SkillActionRunning {
    public func perform(_ action: Action) async -> SkillActionOutcome {
        func data<T>(_ r: Result<T, ActionFailure>, _ wrap: (T) -> SkillData) -> SkillActionOutcome {
            switch r {
            case .success(let v): .read(wrap(v))
            case .failure(let f): .failed(f.line)
            }
        }
        if Task.isCancelled { return .failed(Self.cancelled) }
        switch action {
        case .listTabs:
            return data(await frontTabList()) { .list($0.map { $0.title.isEmpty ? "untitled" : $0.title }) }
        case .readPage:
            // The answer step's budget, not the task loop's shorter page reading.
            return data(await pageTextRead(limit: SkillResult.textLimit)) { .text($0) }
        case .readClipboard:
            return data(await clipboardRead()) { .text($0) }
        default:
            // A skill names its file in the user's words, so a refusal may say them back, as a macro's does; only a
            // spoken command lists several hits.
            let context = fileContext
            fileContext = .macro
            defer { fileContext = context }
            let failure = await run(action, isLast: true)
            if !KeptRead.stands(after: action) { keptRead = nil }
            return failure.map(SkillActionOutcome.failed) ?? .done
        }
    }
}
