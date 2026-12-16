import AppKit
import Foundation
import NoHandsCore

/// The Messages calls the skills make, behind a protocol so the executors are tested with a fake.
@MainActor public protocol MessagesApp {
    /// Sends `text` to `handle` through Messages' AppleScript `send` command.
    func send(_ text: String, to handle: String) async -> ChildResult
    /// Opens Messages on the conversation with `handle` (a new one when there is none). False when nothing opened.
    func openThread(_ handle: String) -> Bool
}

/// The real Messages: `osascript` with one fixed script, and an `sms:` URL.
///
/// Messages' scripting dictionary (macOS 26.6) has `send` (text or a file, to a participant or a chat) and no message
/// class: a script cannot read a conversation's history. The handle and the text reach the script only as `argv`,
/// after `--`; without it osascript reads an argument that starts with `-e` as more script.
public struct MacMessagesApp: MessagesApp {
    public init() {}

    /// iMessage first; with no enabled iMessage account a phone number goes by SMS (an SMS account exists only with
    /// iPhone Text Message Forwarding on). Sending to a participant of the account uses the existing conversation with
    /// that handle or starts one.
    nonisolated static let sendScript = """
        on run argv
            set theHandle to item 1 of argv
            set theText to item 2 of argv
            tell application "Messages"
                set theAccount to missing value
                try
                    set theAccount to first account whose service type is iMessage and enabled is true
                end try
                if theAccount is missing value and theHandle does not contain "@" then
                    try
                        set theAccount to first account whose service type is SMS and enabled is true
                    end try
                end if
                if theAccount is missing value then error "no account" number \(MessagesSkill.noAccountCode)
                send theText to participant theHandle of theAccount
            end tell
            return "sent"
        end run
        """

    /// Generous, because the first send may wait on the Automation prompt.
    nonisolated static let deadline: Duration = .seconds(20)

    /// The osascript arguments: the script, then `--`, then the handle and the text as data.
    nonisolated static func arguments(_ script: String = sendScript, text: String, handle: String) -> [String] {
        ["-e", script, "--", handle, text]
    }

    public func send(_ text: String, to handle: String) async -> ChildResult {
        await ChildProcess.run("/usr/bin/osascript", Self.arguments(text: text, handle: handle), deadline: Self.deadline)
    }

    /// `sms:` is the documented scheme Messages handles; the handle is digits and `+`, or an email address made only of
    /// letters, digits and `._+-@`, so it needs no escaping.
    public func openThread(_ handle: String) -> Bool {
        guard let url = URL(string: "sms:" + handle) else { return false }
        return NSWorkspace.shared.open(url)
    }
}

/// `messages.send(recipient, body, wording)`, class `sends`. `SkillRunner` has shown the draft and put the final text
/// in `body` before this runs, so it sends `body` as given whatever `wording` says. `recipient` must be a resolved
/// handle (`MessagesSkill.handle`); a name fails without a guess.
@MainActor public struct MessagesSend: SkillExecuting {
    public let skill = "messages.send"
    public let grants: [SkillGrant] = [.automation(app: MessagesSkill.app)]
    let app: any MessagesApp

    public init(app: any MessagesApp = MacMessagesApp()) { self.app = app }

    public func effect(of call: SkillCall) -> SkillEffect? { MessagesSkill.effect(call) }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let recipient = cleared.call.text("recipient") ?? ""
        guard let handle = MessagesSkill.handle(recipient) else { return .failed(MessagesSkill.unresolvedLine(recipient)) }
        let body = cleared.call.text("body") ?? ""
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failed(MessagesSkill.emptyLine) }
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        return MessagesSkill.sendOutcome(await app.send(body, to: handle), handle: handle)
    }
}

/// `messages.open_thread(recipient)`, class `none`: brings Messages to the front on the conversation with a resolved
/// handle. A URL open, so it needs no Automation grant.
@MainActor public struct MessagesOpenThread: SkillExecuting {
    public let skill = "messages.open_thread"
    public let grants: [SkillGrant] = []
    let app: any MessagesApp

    public init(app: any MessagesApp = MacMessagesApp()) { self.app = app }

    public func effect(of call: SkillCall) -> SkillEffect? { MessagesSkill.effect(call) }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let recipient = cleared.call.text("recipient") ?? ""
        guard let handle = MessagesSkill.handle(recipient) else { return .failed(MessagesSkill.unresolvedLine(recipient)) }
        return app.openThread(handle) ? .done(MessagesSkill.openedLine(handle)) : .failed(MessagesSkill.openFailedLine)
    }
}
