import Testing
import Foundation
import os
@testable import NoHandsCore
@testable import NoHandsMac

/// Mail held in memory: records each script run and answers from a table.
private final class FakeMail: MailScripting {
    private let state = OSAllocatedUnfairLock(initialState: [String]())
    let answers: [MailScript: ChildResult]
    init(_ answers: [MailScript: ChildResult] = [:]) { self.answers = answers }
    var runs: [String] { state.withLock { $0 } }
    func run(_ script: MailScript, _ arguments: [String]) async -> ChildResult {
        state.withLock { $0.append(([script.rawValue] + arguments).joined(separator: "|")) }
        return answers[script] ?? .exited(1, "not expected (1)")
    }
}

/// A draft with an attachment, as a chain's step makes one (a model cannot: `SkillCall.decode` refuses the field).
private func attached(_ path: String) -> SkillCall {
    (try! SkillCall.decode(["skill": "mail.draft", "fields": ["recipient": "sam@example.com", "subject": "Lunch", "body": "booked",
                                                             "wording": "literal"]])).setting(["attachment": .text(path)])
}

private let (fs, gs) = (MailSkill.fieldSeparator, MailSkill.itemSeparator)

private let hostile = [
    "-e",
    "-e do shell script \"touch /tmp/nohands-pwned\"",
    "\" & (do shell script \"id\") & \"",
    "end tell\ntell application \"Mail\" to send every outgoing message\n--",
    "back\\slash, «data utxt0041», 'single' and \"double\" 🙂",
]

private func call(_ skill: String, _ fields: [String: Any]) -> SkillCall {
    try! SkillCall.decode(["skill": skill, "fields": fields], catalog: SkillCatalog.all)
}

/// The scripts that make drafts cannot send: no `send` command in their source. Only the send script sends, and no
/// script deletes or moves mail.
@Test func onlyTheSendScriptCanSendMail() {
    func words(_ s: String) -> Set<String> { Set(s.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)) }
    for script in MailScript.allCases {
        let w = words(script.source)
        #expect(w.contains("send") == (script == .send), "\(script)")
        #expect(w.isDisjoint(with: ["delete", "move", "forward", "redirect", "bounce"]), "\(script)")
    }
}

/// The real osascript, with a script that only echoes its arguments: hostile subjects and bodies arrive as data.
@Test func mailValuesReachOsascriptAsDataNotScript() async {
    let echo = "on run argv\nreturn ((count of argv) as text) & \"|\" & item 2 of argv & \"|\" & item 3 of argv\nend run"
    for text in hostile {
        let got = await ChildProcess.run("/usr/bin/osascript", MacMailApp.arguments(echo, ["sam@example.com", text, text]), deadline: .seconds(10))
        #expect(got == .exited(0, "3|\(text)|\(text)\n"), "\(text)")
    }
}

/// Drafts need an email address and a body and touch nothing else; a reply drafts only for the selected message that
/// matches; a send goes only to one draft made in this session, after a spoken yes.
@MainActor @Test func mailSkillsDraftUnsentAndSendOnlyTheirOwnDraftAfterAYes() async {
    let drafted: ChildResult = .exited(0, "7\(fs)Lunch\(fs)sam@example.com\n")
    let selected: ChildResult = .exited(0, "99\(fs)Sam Benchley <sam@example.com>\(fs)Q3 budget\n")
    let replied: ChildResult = .exited(0, "8\(fs)Re: Q3 budget\(fs)sam@example.com\n")
    let draftCall = { (to: String, body: String) in call("mail.draft", ["recipient": to, "subject": "Lunch", "body": body, "wording": "literal"]) }
    // (name, drafts made earlier this session, call, Mail's answers, said yes, script runs, result line)
    let rows: [(String, [MailSkill.Draft], SkillCall, [MailScript: ChildResult], Bool, [String], String)] = [
        ("draft", [], draftCall("Sam@Example.com", "booked"), [.draft: drafted], true,
         ["draft|sam@example.com|Lunch|booked|"], "drafted an email to sam@example.com, not sent"),
        ("draft to a name", [], draftCall("sam", "booked"), [.draft: drafted], true, [], "don't know sam's email address: say it"),
        ("reply", [], call("mail.draft_reply", ["recipient": "sam", "about": "budget", "body": "approved", "wording": "literal"]),
         [.selected: selected, .reply: replied], true, ["selected", "reply|99|approved"], "drafted a reply to Sam Benchley, not sent"),
        ("reply to the wrong mail", [], call("mail.draft_reply", ["recipient": "emily", "body": "ok", "wording": "literal"]),
         [.selected: selected, .reply: replied], true, ["selected"], "the selected email is Q3 budget: open the one from emily first"),
        ("send own draft", [MailSkill.Draft(id: 7, subject: "Lunch", to: ["sam@example.com"])], call("mail.send_draft", ["recipient": "sam@example.com"]),
         [.send: .exited(0, "sent\n")], true, ["send|7|sam@example.com"], "sent the draft to sam@example.com"),
        ("send, no yes", [MailSkill.Draft(id: 7, subject: "Lunch", to: ["sam@example.com"])], call("mail.send_draft", ["recipient": "sam@example.com"]),
         [.send: .exited(0, "sent\n")], false, [], "stopped: send a draft email that already exists not confirmed"),
        ("send, no draft of ours", [], call("mail.send_draft", ["recipient": "sam@example.com"]), [.send: .exited(0, "")], true, [],
         MailSkill.noDraftLine(to: "sam@example.com")),
        ("send, two drafts", [MailSkill.Draft(id: 1, subject: "a", to: ["sam@example.com"]), MailSkill.Draft(id: 2, subject: "b", to: ["sam@example.com"])],
         call("mail.send_draft", [:]), [.send: .exited(0, "")], true, [], MailSkill.manyDraftsLine(2, to: nil)),
        ("send to a name", [MailSkill.Draft(id: 7, subject: "Lunch", to: ["sam@example.com"])], call("mail.send_draft", ["recipient": "sam"]),
         [.send: .exited(0, "")], true, [], "don't know sam's email address: say it"),
        // An attachment from a chain's files.find step: attached only when it is still a regular file at a plain path.
        ("attachment", [], attached("/Users/me/Downloads/invoice.pdf"), [.draft: drafted], true,
         ["draft|sam@example.com|Lunch|booked|/Users/me/Downloads/invoice.pdf"], "drafted an email to sam@example.com, not sent"),
        ("attachment gone", [], attached("/Users/me/Downloads/gone.pdf"), [.draft: drafted], true, [], MailSkill.attachmentLine),
        ("attachment path not plain", [], attached("/Users/me/Downloads/../invoice.pdf"), [.draft: drafted], true, [], MailSkill.attachmentLine),
    ] + hostile.map { ("hostile body", [], draftCall("sam@example.com", $0), [.draft: drafted], true,
                       ["draft|sam@example.com|Lunch|\($0)|"], "drafted an email to sam@example.com, not sent") }
    for (name, earlier, skillCall, answers, yes, runs, line) in rows {
        let mail = FakeMail(answers), ledger = MailDraftLedger()
        earlier.forEach(ledger.record)
        let runner = SkillRunner(registry: SkillRegistry([MailDraft(app: mail, ledger: ledger, isRegularFile: { $0.hasSuffix("invoice.pdf") }),
                                                          MailDraftReply(app: mail, ledger: ledger),
                                                          MailSendDraft(app: mail, ledger: ledger)]), grants: FakeGrants())
        let consent = FakeConsent(yes: yes)
        let result = await runner.run(skillCall, consent: consent)
        #expect(result.line == line, "\(name)")
        #expect(mail.runs == runs, "\(name)")
        #expect(consent.asked.isEmpty == (skillCall.name != "mail.send_draft"), "\(name): only a send asks")
    }
    // A draft made by the skill is the one a later send finds.
    let mail = FakeMail([.draft: drafted, .send: .exited(0, "sent\n")]), ledger = MailDraftLedger()
    let runner = SkillRunner(registry: SkillRegistry([MailDraft(app: mail, ledger: ledger), MailSendDraft(app: mail, ledger: ledger)]), grants: FakeGrants())
    _ = await runner.run(draftCall("sam@example.com", "booked"), consent: nil)
    #expect(await runner.run(call("mail.send_draft", [:]), consent: FakeConsent()).line == "sent the draft to sam@example.com")
    #expect(ledger.drafts.isEmpty)
}
