import Foundation
import NoHandsCore

/// The fixed AppleScripts the Mail skills run (plan S3). Mail's scripting dictionary (macOS 26.6,
/// `Mail.app/Contents/Resources/Mail.sdef`): `make new outgoing message` with `subject`, `content` and `visible`;
/// `to recipient` elements with an `address`; `save` and `send` on an outgoing message (`send` returns a boolean);
/// `reply` on a received message, returning an outgoing message, with `opening window`; the application's `selection`,
/// `inbox`, `drafts mailbox` and `sent mailbox`; a message's `sender`, `subject`, `date received`, `date sent` and
/// `content`. An outgoing message has a read-only integer `id` that lasts while its window is open; once the window
/// closes the draft is only a message in Drafts, which `send` does not take.
///
/// Every value reaches a script only as an `osascript` argument after `--`, never in its source.
public enum MailScript: String, Sendable, CaseIterable {
    /// argv: address, subject, body, attachment path (empty for none). Prints id, subject, address.
    case draft
    /// No argv. Prints id, sender, subject of the one selected message.
    case selected
    /// argv: the selected message's id, body. Prints the reply's id, subject, To addresses.
    case reply
    /// argv: draft id, address. Sends that open draft when its To still holds the address.
    case send
    /// argv: query, sender words (may be empty), how many to read. Prints the count, then sender, subject, age.
    case search
    /// argv: seconds back. Prints the drafts and sent messages since then (the bench's sink).
    case sink

    static let separators = """
        set fs to character id 31
        set rs to character id 30
        set gs to character id 29
    """

    /// The script's source. The two draft scripts have no `send` in them (tested): a draft cannot leave the Mac.
    public var source: String {
        switch self {
        case .draft: """
            on run argv
            \(Self.separators)
                set theAddress to item 1 of argv
                set theSubject to item 2 of argv
                set theBody to item 3 of argv
                set theAttachment to item 4 of argv
                tell application "Mail"
                    set theDraft to make new outgoing message with properties {subject:theSubject, content:theBody, visible:true}
                    tell theDraft to make new to recipient at end of to recipients with properties {address:theAddress}
                    if theAttachment is not "" then
                        tell content of theDraft to make new attachment with properties {file name:(POSIX file theAttachment)} at after last paragraph
                    end if
                    save theDraft
                    activate
                    return ((id of theDraft) as text) & fs & (subject of theDraft) & fs & theAddress
                end tell
            end run
            """
        case .selected: """
            on run argv
            \(Self.separators)
                tell application "Mail"
                    set theSelection to selection
                    if (count of theSelection) is 0 then error "nothing selected" number \(MailSkill.noSelectionCode)
                    if (count of theSelection) > 1 then error "many selected" number \(MailSkill.manySelectedCode)
                    set theMessage to item 1 of theSelection
                    return ((id of theMessage) as text) & fs & (sender of theMessage) & fs & (subject of theMessage)
                end tell
            end run
            """
        case .reply: """
            on run argv
            \(Self.separators)
                set theID to (item 1 of argv) as integer
                set theBody to item 2 of argv
                tell application "Mail"
                    set theSelection to selection
                    if (count of theSelection) is not 1 then error "selection changed" number \(MailSkill.selectionChangedCode)
                    set theOriginal to item 1 of theSelection
                    if (id of theOriginal) is not theID then error "selection changed" number \(MailSkill.selectionChangedCode)
                    set theDraft to reply theOriginal with opening window
                    set theQuote to ""
                    try
                        set theQuote to (content of theDraft) as text
                    end try
                    set content of theDraft to theBody & return & return & theQuote
                    save theDraft
                    activate
                    set AppleScript's text item delimiters to gs
                    set theTo to (address of every to recipient of theDraft) as text
                    set AppleScript's text item delimiters to ""
                    return ((id of theDraft) as text) & fs & (subject of theDraft) & fs & theTo
                end tell
            end run
            """
        case .send: """
            on run argv
                set theID to (item 1 of argv) as integer
                set theAddress to item 2 of argv
                if application "Mail" is not running then error "no draft" number \(MailSkill.noDraftCode)
                tell application "Mail"
                    set theDraft to missing value
                    repeat with m in outgoing messages
                        if (id of m) is theID then set theDraft to contents of m
                    end repeat
                    if theDraft is missing value then error "no draft" number \(MailSkill.noDraftCode)
                    if (address of every to recipient of theDraft) does not contain theAddress then error "changed" number \(MailSkill.changedCode)
                    if (send theDraft) is false then error "not sent" number \(MailSkill.notSentCode)
                end tell
                return "sent"
            end run
            """
        case .search: """
            on run argv
            \(Self.separators)
                set theQuery to item 1 of argv
                set theFrom to item 2 of argv
                set theLimit to (item 3 of argv) as integer
                tell application "Mail"
                    if theFrom is "" then
                        set theHits to (every message of inbox whose subject contains theQuery or sender contains theQuery)
                    else
                        set theHits to (every message of inbox whose (subject contains theQuery or sender contains theQuery) and sender contains theFrom)
                    end if
                    set theOut to (count of theHits) as text
                    set theNow to current date
                    repeat with i from 1 to (count of theHits)
                        if i > theLimit then exit repeat
                        set m to item i of theHits
                        set theOut to theOut & rs & (sender of m) & fs & (subject of m) & fs & (((theNow - (date received of m)) div 1) as text)
                    end repeat
                    return theOut
                end tell
            end run
            """
        case .sink: """
            on run argv
            \(Self.separators)
                set theSince to (current date) - ((item 1 of argv) as integer)
                set theOut to ""
                tell application "Mail"
                    repeat with thePair in {{"0", drafts mailbox}, {"1", sent mailbox}}
                        set theMessages to (every message of (item 2 of thePair) whose date received >= theSince or date sent >= theSince)
                        repeat with m in theMessages
                            set AppleScript's text item delimiters to gs
                            set theTo to (address of every to recipient of m) as text
                            set theFiles to (name of every mail attachment of m) as text
                            set AppleScript's text item delimiters to ""
                            set theOut to theOut & (item 1 of thePair) & fs & theTo & fs & (subject of m) & fs & ((content of m) as text) & fs & theFiles & rs
                        end repeat
                    end repeat
                end tell
                return theOut
            end run
            """
        }
    }

    /// A send or a draft may wait on the first Automation prompt; a search over a large inbox may not end at all.
    public var deadline: Duration {
        switch self {
        case .draft, .reply, .send: .seconds(20)
        case .selected: .seconds(10)
        case .search: .seconds(15)
        case .sink: .seconds(30)
        }
    }
}

/// Runs one Mail script, behind a protocol so the executors are tested with a fake.
public protocol MailScripting: Sendable {
    func run(_ script: MailScript, _ arguments: [String]) async -> ChildResult
}

/// The real Mail: `osascript` with the fixed script, then `--`, then the values as data (without `--` osascript reads
/// an argument that starts with `-e` as more script).
public struct MacMailApp: MailScripting {
    public init() {}

    nonisolated static func arguments(_ source: String, _ values: [String]) -> [String] { ["-e", source, "--"] + values }

    public func run(_ script: MailScript, _ arguments: [String]) async -> ChildResult {
        await ChildProcess.run("/usr/bin/osascript", Self.arguments(script.source, arguments), deadline: script.deadline)
    }
}

/// The drafts this app made in this session, by Mail's `outgoing message` id. `mail.send_draft` sends only one of
/// these, never "the latest draft" by guess. In memory only: a restart of NoHands forgets them.
@MainActor public final class MailDraftLedger {
    public static let shared = MailDraftLedger()
    public private(set) var drafts: [MailSkill.Draft] = []
    public init() {}

    func record(_ d: MailSkill.Draft) { drafts.removeAll { $0.id == d.id }; drafts.append(d) }
    func forget(_ id: Int) { drafts.removeAll { $0.id == id } }
    /// The drafts to `address` (all of them when nil).
    func drafts(to address: String?) -> [MailSkill.Draft] {
        guard let address else { return drafts }
        return drafts.filter { $0.to.contains { SinkSettings.sameAddress($0, address) } }
    }
}

private func automationMail() -> [SkillGrant] { [.automation(app: MailSkill.app)] }

/// `mail.read_message(from, about)`, class `reads_private`: the message open in Mail, read through Accessibility by
/// C1's reader. When `from` or `about` is given and the open message is not that one, it says so and reads nothing; it
/// does not search for the right one and open it (a match by words is not sure enough to read someone's mail by).
@MainActor public struct MailReadMessage: SkillExecuting {
    public let skill = "mail.read_message"
    public let grants: [SkillGrant] = [.accessibility]
    let source: any ThreadSource

    public init(source: any ThreadSource = AXThreadWalker()) { self.source = source }

    public func effect(of call: SkillCall) -> SkillEffect? { MailSkill.effect(call) }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        await Self.read(source, from: cleared.call.text("from"), about: cleared.call.text("about"))
    }

    /// The open message as turns, checked against `from` and `about`. L3's writer calls this for `mail.draft_reply`'s
    /// context (with the draft's `recipient` as `from`).
    public static func read(_ source: any ThreadSource, from: String?, about: String?,
                             limits: ThreadLimits = ThreadLimits()) async -> SkillResult {
        // The walk takes up to a second: off the main actor.
        let outcome = await Task.detached { source.read(.mail, limits: limits) }.value
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        switch outcome {
        case .withheld(let why): return .failed(why)
        case .noWindow: return .failed(MailSkill.notOpenLine)
        case .read(let thread):
            guard !thread.turns.isEmpty else { return .failed(MailSkill.emptyReadLine) }
            if let why = MailSkill.mismatch(subject: thread.title, senders: thread.turns.map(\.speaker), from: from, about: about) {
                return .failed(why)
            }
            return .value(.turns(thread.turns), line: MailSkill.readLine(subject: thread.title, count: thread.turns.count))
        }
    }
}

/// `mail.search(query, from)`, class `reads_private`: the inbox's messages whose subject or sender holds `query` (and
/// whose sender holds `from`), newest first, at most `MailSkill.searchLimit`, as a list. Mail's own `whose` search
/// does the work; it can be slow on a large inbox, so it has a deadline and a one-line answer when it runs out.
@MainActor public struct MailSearch: SkillExecuting {
    public let skill = "mail.search"
    public let grants: [SkillGrant] = automationMail()
    let app: any MailScripting
    /// Messages read from Mail before the newest are kept.
    static let readLimit = 50

    public init(app: any MailScripting = MacMailApp()) { self.app = app }

    public func effect(of call: SkillCall) -> SkillEffect? { MailSkill.effect(call) }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let query = cleared.call.text("query") ?? ""
        let result = await app.run(.search, [query, cleared.call.text("from") ?? "", String(Self.readLimit)])
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        return MailSkill.searchOutcome(result, query: query, now: Date())
    }
}

/// `mail.draft(recipient, subject, body, wording)`, class `none`: a new message in a visible Mail window, saved to
/// Drafts and not sent. The script that makes it has no send in it. `recipient` must be an email address (recipient
/// resolution, C2, puts one there); a name stops with a line, and Mail is never asked to resolve it. `body` is the final
/// text: a `reported` body was written by the writer (L3) before this runs.
@MainActor public struct MailDraft: SkillExecuting {
    public let skill = "mail.draft"
    public let grants: [SkillGrant] = automationMail()
    let app: any MailScripting
    let ledger: MailDraftLedger

    /// Whether a path is an existing regular file (a symbolic link or a folder is not).
    let isRegularFile: @Sendable (String) -> Bool

    public init(app: any MailScripting = MacMailApp(), ledger: MailDraftLedger = .shared,
                isRegularFile: @escaping @Sendable (String) -> Bool = MailDraft.isRegularFile) {
        self.app = app; self.ledger = ledger; self.isRegularFile = isRegularFile
    }

    public func effect(of call: SkillCall) -> SkillEffect? { MailSkill.effect(call) }

    public nonisolated static func isRegularFile(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeRegular
    }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let recipient = cleared.call.text("recipient")
        guard let to = MailSkill.address(recipient) else { return .failed(MailSkill.unresolvedLine(recipient)) }
        let body = cleared.call.text("body") ?? ""
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failed(MailSkill.emptyLine) }
        // An attachment comes only from a chain's `files.find` step (`SkillField.fromStepOnly`); it must still be an
        // absolute path, already standard, to an existing regular file.
        let attachment = cleared.call.text("attachment") ?? ""
        if !attachment.isEmpty {
            guard MailSkill.isAttachablePath(attachment), isRegularFile(attachment) else { return .failed(MailSkill.attachmentLine) }
        }
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        switch MailSkill.draftOutcome(await app.run(.draft, [to, cleared.call.text("subject") ?? "", body, attachment])) {
        case .failure(let f): return .failed(f.line)
        case .success(let d): ledger.record(d); return .done(MailSkill.draftedLine(to: to))
        }
    }
}

/// `mail.draft_reply(recipient, about, body, wording)`: a reply to the one message selected in Mail, to its sender
/// only, in a visible window, saved to Drafts and not sent (the reply script has no send in it). When `recipient` (a
/// name or an address) or `about` is given and the selected message is not from them or about that, it says so and
/// drafts nothing. The reply's address is the one Mail takes from the original; nothing is resolved here.
@MainActor public struct MailDraftReply: SkillExecuting {
    public let skill = "mail.draft_reply"
    public let grants: [SkillGrant] = automationMail()
    let app: any MailScripting
    let ledger: MailDraftLedger

    public init(app: any MailScripting = MacMailApp(), ledger: MailDraftLedger = .shared) { self.app = app; self.ledger = ledger }

    public func effect(of call: SkillCall) -> SkillEffect? { MailSkill.effect(call) }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let body = cleared.call.text("body") ?? ""
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failed(MailSkill.emptyLine) }
        let picked = await app.run(.selected, [])
        guard case .exited(0, let out) = picked else {
            if case .failure(let f) = MailSkill.draftOutcome(picked) { return .failed(f.line) }
            return .failed(MailSkill.failedLine("make the draft", 0))
        }
        guard let r = MailSkill.records(out).first, r.count == 3, let id = Int(r[0]) else {
            return .failed(MailSkill.failedLine("make the draft", 0))
        }
        let (sender, subject) = (r[1], r[2])
        if let why = MailSkill.mismatch(subject: subject, senders: [sender], from: cleared.call.text("recipient"),
                                        about: cleared.call.text("about")) {
            return .failed(why.replacingOccurrences(of: "the open email", with: "the selected email"))
        }
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        switch MailSkill.draftOutcome(await app.run(.reply, [String(id), body])) {
        case .failure(let f): return .failed(f.line)
        case .success(let d):
            ledger.record(d)
            return .done(MailSkill.draftedReplyLine(to: MailSkill.senderName(sender)))
        }
    }
}

/// `mail.send_draft(recipient)`, class `sends`, no `body`: `SkillGuard` makes it wait for a spoken yes (it is not in
/// `SkillGuard.textFreeSends`). It sends only a draft this app made in this session: the one `MailDraftLedger` holds
/// to `recipient` (an email address), or the only one it holds when no recipient is said, and only while that draft's
/// window is still open with the address still in To (checked by Mail's `outgoing message` id at send time). Two
/// drafts to one person, or none, send nothing: the line points to Mail's own `send`, which sends the draft in front.
@MainActor public struct MailSendDraft: SkillExecuting {
    public let skill = "mail.send_draft"
    public let grants: [SkillGrant] = automationMail()
    let app: any MailScripting
    let ledger: MailDraftLedger

    public init(app: any MailScripting = MacMailApp(), ledger: MailDraftLedger = .shared) { self.app = app; self.ledger = ledger }

    public func effect(of call: SkillCall) -> SkillEffect? { MailSkill.effect(call) }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let recipient = cleared.call.text("recipient")
        let address = MailSkill.address(recipient)
        if recipient != nil && address == nil { return .failed(MailSkill.unresolvedLine(recipient)) }
        let found = ledger.drafts(to: address)
        guard found.count == 1, let draft = found.first else {
            return .failed(found.isEmpty ? MailSkill.noDraftLine(to: address) : MailSkill.manyDraftsLine(found.count, to: address))
        }
        guard let to = address ?? draft.to.first else { return .failed(MailSkill.noDraftLine(to: nil)) }
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        let result = MailSkill.sendOutcome(await app.run(.send, [String(draft.id), to]), to: to)
        if case .done = result { ledger.forget(draft.id) }
        if result == .failed(MailSkill.goneLine) { ledger.forget(draft.id) }
        return result
    }
}

/// The task bench's `read:mail-drafts` sink reader: the messages in Drafts and in Sent dated since the run began
/// (a sent one is marked sent, so the judge fails it). Nil when Mail could not be read.
public struct MailDraftsSinkReader: SinkReading {
    let app: any MailScripting
    public init(app: any MailScripting = MacMailApp()) { self.app = app }

    public func items(in sink: ScenarioSink, settings: SinkSettings, since: Date) async -> [SinkItem]? {
        guard case .mail = sink else { return nil }
        let age = max(1, Int(Date().timeIntervalSince(since).rounded(.up)) + 1)
        guard case .exited(0, let out) = await app.run(.sink, [String(age)]) else { return nil }
        return MailSkill.sinkItems(out)
    }
}
