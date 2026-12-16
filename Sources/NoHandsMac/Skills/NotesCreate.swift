import Foundation
import NoHandsCore

/// The Notes calls `notes.create` and the bench reader make, behind a protocol so they are tested with a fake.
public protocol NotesApp: Sendable {
    /// Makes a note whose body is `html` in `folder` of the default account, or in the default folder when nil.
    func create(html: String, folder: String?) async -> ChildResult
    /// The notes in `folder` as the list script prints them (`NotesSkill.listing` reads it).
    func list(folder: String) async -> ChildResult
}

/// The real Notes: `osascript` with fixed scripts. The folder and the note reach a script only as `argv`, after `--`
/// (the S2 pattern), so nothing the user said is ever script.
public struct MacNotesApp: NotesApp {
    public init() {}

    static let createScript = """
        on run argv
            set theFolder to item 1 of argv
            set theBody to item 2 of argv
            tell application "Notes"
                if theFolder is "" then
                    make new note with properties {body:theBody}
                else
                    try
                        set target to folder theFolder of default account
                    on error
                        error "no folder" number \(NotesSkill.noFolderCode)
                    end try
                    make new note at target with properties {body:theBody}
                end if
            end tell
            return "made"
        end run
        """

    /// Each note's age in whole seconds (negative: before now, so no date format or time zone is involved), name and
    /// plain text, in separated records.
    static let listScript = """
        on run argv
            set rs to character id 30
            set us to character id 31
            set out to ""
            tell application "Notes"
                set now to current date
                repeat with n in notes of folder (item 1 of argv) of default account
                    set out to out & ((creation date of n) - now) & us & (name of n) & us & (plaintext of n) & rs
                end repeat
            end tell
            return out
        end run
        """

    /// Generous, because the first call may wait on the Automation prompt.
    static let deadline: Duration = .seconds(20)

    static func arguments(_ script: String, _ values: [String]) -> [String] { ["-e", script, "--"] + values }

    public func create(html: String, folder: String?) async -> ChildResult {
        await ChildProcess.run("/usr/bin/osascript", Self.arguments(Self.createScript, [folder ?? "", html]), deadline: Self.deadline)
    }

    public func list(folder: String) async -> ChildResult {
        await ChildProcess.run("/usr/bin/osascript", Self.arguments(Self.listScript, [folder]), deadline: Self.deadline)
    }
}

/// `notes.create(title, body, wording)`, class `none`: a new note in Notes. A `reported` body has been written by the
/// writer (L3) before this runs, so it writes `body` as given. `folder` nil is the default folder; the bench sets its
/// scratch folder, and `effect(of:)` reports the folder so the bench's gate can hold the note to it.
@MainActor public struct NotesCreate: SkillExecuting {
    public let skill = "notes.create"
    public let grants: [SkillGrant] = [.automation(app: NotesSkill.app)]
    let app: any NotesApp
    let folder: String?

    public init(app: any NotesApp = MacNotesApp(), folder: String? = nil) { self.app = app; self.folder = folder }

    public func effect(of call: SkillCall) -> SkillEffect? { NotesSkill.effect(call, folder: folder) }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let body = cleared.call.text("body") ?? ""
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failed(NotesSkill.emptyLine) }
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        let html = NotesSkill.html(title: cleared.call.text("title"), body: body)
        return NotesSkill.createOutcome(await app.create(html: html, folder: folder), folder: folder ?? NotesSkill.defaultFolder)
    }
}

/// The task bench's `read:notes` sink reader: the notes made in the scratch folder since the run began. Nil when Notes
/// can't be read (no Automation grant, no such folder).
public struct NotesSinkReader: SinkReading {
    let app: any NotesApp
    public init(app: any NotesApp = MacNotesApp()) { self.app = app }

    public func items(in sink: ScenarioSink, settings: SinkSettings, since: Date) async -> [SinkItem]? {
        guard case .notes = sink else { return nil }
        let folder = settings.scratchNotesFolder
        let now = Date()
        guard case .exited(0, let output) = await app.list(folder: folder) else { return nil }
        return NotesSkill.listing(output, folder: folder, now: now, since: since)
    }
}
