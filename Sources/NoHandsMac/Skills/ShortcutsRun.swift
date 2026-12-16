import Foundation
import NoHandsCore

/// The user's shortcuts, through the `shortcuts` command-line tool. Names reach it as one argument, never through a
/// shell. Neither listing nor running needs a macOS grant (`shortcuts(1)`; the Do Not Disturb shortcut already runs
/// this way); a shortcut's own actions may ask for their own permissions the first time they run.
public protocol ShortcutsApp: Sendable {
    /// The installed shortcuts' names, nil when the list could not be read.
    func list() async -> [String]?
    /// Runs one shortcut by its exact name; a stop ends the wait (and the command-line tool) at once.
    func run(_ name: String, deadline: Duration) async -> ChildResult
}

public struct MacShortcutsApp: ShortcutsApp {
    static let tool = "/usr/bin/shortcuts"
    public init() {}

    public func list() async -> [String]? {
        guard case .exited(0, let output) = await ChildProcess.run(Self.tool, ["list"], deadline: .seconds(10), stopOnCancel: true)
        else { return nil }
        return ShortcutsRun.names(output)
    }

    public func run(_ name: String, deadline: Duration) async -> ChildResult {
        // `--` is not needed: `shortcuts run` takes the name as its one positional argument, and a name starting with
        // a dash is refused before this (`ShortcutsRun.runnable`).
        await ChildProcess.run(Self.tool, ["run", name], deadline: deadline, stopOnCancel: true)
    }
}

/// `shortcuts.run(name)` (plan S7). Class `none`, but it runs without asking only when the user's own words named the
/// shortcut (`ShortcutMatch.plan`, in `precheck`, before any consent): a shortcut the model chose that the user did not
/// name waits for a spoken yes naming it, and with nobody to ask it is refused. Close names ask which.
@MainActor public struct ShortcutsRun: SkillExecuting {
    public let skill = "shortcuts.run"
    public let grants: [SkillGrant] = []
    let app: any ShortcutsApp
    /// How long a shortcut may run before NoHands stops waiting for it.
    public static let deadline: Duration = .seconds(30)
    public static let listFailedLine = "can't read your shortcuts: open Shortcuts once and try again"

    public init(app: any ShortcutsApp = MacShortcutsApp()) { self.app = app }

    public func precheck(_ call: SkillCall, said: String?) async -> SkillPrecheck {
        guard let heard = call.text("name") else { return .stop(.failed("say the shortcut's name")) }
        guard let installed = await app.list() else { return .stop(.failed(Self.listFailedLine)) }
        switch ShortcutMatch.plan(heard, said: said, installed: installed.filter(Self.runnable)) {
        case .run(let name): return .proceed(call.replacing("name", with: name))
        case .confirm(let name): return .confirm(call.replacing("name", with: name), what: ShortcutMatch.confirmLine(name))
        case .choose(let line, let options): return .stop(.needsChoice(line, options: options))
        case .notFound(let line): return .stop(.failed(line))
        }
    }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        guard let name = cleared.call.text("name"), Self.runnable(name) else { return .failed("say the shortcut's name") }
        switch await app.run(name, deadline: Self.deadline) {
        case .exited(0, _): return .done("ran \(name)")
        case _ where Task.isCancelled: return .failed(ActionExecutor.cancelled)
        case .timedOut: return .failed("\(name) didn't finish in \(Self.deadline.components.seconds) s")
        case .exited, .couldNotStart: return .failed("the shortcut \(name) failed")
        }
    }

    /// One name per line of `shortcuts list`, blank lines left out.
    nonisolated static func names(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// A name `shortcuts run` reads as a name: not empty and not starting with a dash (an option).
    nonisolated static func runnable(_ name: String) -> Bool { !name.isEmpty && !name.hasPrefix("-") }
}
