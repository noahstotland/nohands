import Testing
import Foundation
@testable import NoHandsCore

/// The open (or selected) message is used only when it is the one named; otherwise one line says which is open.
@Test func aMailIsReadOrRepliedToOnlyWhenItIsTheOneNamed() {
    let sam = ["Sam Benchley <sam@example.com>"]
    // (subject, senders, from, about, mismatch line or nil)
    let rows: [(String?, [String], String?, String?, String?)] = [
        ("Q3 budget approved", sam, nil, nil, nil),
        ("Q3 budget approved", sam, "sam", "the budget", nil),
        ("Q3 budget approved", sam, "SAM@example.com", nil, nil),
        ("Q3 budget approved", ["HR Team"], "hr", "the email about budget", nil),
        ("Q3 budget approved", sam, "emily", nil, "the open email is Q3 budget approved: open the one from emily first"),
        ("Q3 budget approved", sam, nil, "offsite", "the open email is Q3 budget approved: open the one about offsite first"),
        ("Q3 budget approved", sam, "emily", "offsite", "the open email is Q3 budget approved: open the one from emily about offsite first"),
        (nil, sam, "sam", "budget", "can't tell which email is open: open the one from sam about budget first"),
        ("Budget", ["Samantha Lee"], "sam", nil, nil),
    ]
    for (subject, senders, from, about, want) in rows {
        #expect(MailSkill.mismatch(subject: subject, senders: senders, from: from, about: about) == want, "\(String(describing: from)) \(String(describing: about))")
    }
}

/// Only an email address is a mail recipient, and the bench sees a draft land in Drafts and refuses every Mail send.
@Test func theBenchGateLetsOnlyAnUnsentDraftThrough() throws {
    func call(_ skill: String, _ fields: [String: Any]) throws -> SkillCall { try SkillCall.decode(["skill": skill, "fields": fields]) }
    #expect(MailSkill.address(" Sam@Example.com ") == "sam@example.com")
    #expect(MailSkill.address("sam") == nil)
    #expect(MailSkill.address("+15550100199") == nil)
    let draft = try call("mail.draft", ["recipient": "sam@example.com", "body": "hi", "wording": "literal"])
    let me = SinkSettings(ownAddress: "me@example.com")
    let spec = AssistantSpec(kind: .compose, needs: ["mail.draft"], sink: .mail(send: false), result: AssistantResult(from: .sink))
    #expect(spec.refusal(MailSkill.effect(draft), settings: me) == nil)
    #expect(spec.refusal(SkillEffect(skill: "mail.draft", address: "sam@example.com"), settings: me) != nil)
    let sender = AssistantSpec(kind: .compose, needs: ["mail.send_draft"], sink: .mail(send: false), result: AssistantResult(from: .sink))
    #expect(sender.refusal(MailSkill.effect(try call("mail.send_draft", ["recipient": "me@example.com"])), settings: me) != nil)
}

/// Script output reads back field by field; a subject full of punctuation or quotes cannot shift a field.
@Test func mailScriptOutputReadsBackByField() {
    let (rs, fs, gs) = (MailSkill.recordSeparator, MailSkill.fieldSeparator, MailSkill.itemSeparator)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let odd = "Re: \"budget\", 50% | done; <ok>\ttab"
    let out = "12\(rs)Sam <sam@example.com>\(fs)\(odd)\(fs)3600\(rs)Emily\(fs)Older\(fs)86400\(rs)Eve\(fs)Newest\(fs)60\n"
    guard case .value(.list(let items), let line) = MailSkill.searchOutcome(.exited(0, out), query: "budget", now: now) else {
        Issue.record("no list"); return
    }
    #expect(items.map { $0.components(separatedBy: ": ").first! } == ["Eve", "Sam", "Emily"])
    #expect(items[1].contains(odd))
    #expect(line == "found 12 emails about budget, showing the newest 3")
    #expect(MailSkill.searchOutcome(.exited(0, "0\n"), query: "x", now: now) == .failed("no email in your inbox matches x"))
    #expect(MailSkill.searchOutcome(.timedOut, query: "x", now: now) == .failed(MailSkill.searchTimeoutLine))
    #expect(MailSkill.draft("41\(fs)Re: hi\(fs)Sam@Example.com\(gs)b@x.io\n") == MailSkill.Draft(id: 41, subject: "Re: hi", to: ["sam@example.com", "b@x.io"]))
    let sink = MailSkill.sinkItems("0\(fs)sam@example.com\(fs)Lunch\(fs)Booked.\(fs)\(rs)1\(fs)a@x.io\(gs)b@x.io\(fs)Inv\(fs)PDF\(fs)inv.pdf\(rs)")
    #expect(sink == [SinkItem(container: "Drafts", to: ["sam@example.com"], title: "Lunch", text: "Booked."),
                     SinkItem(container: "Sent", to: ["a@x.io", "b@x.io"], title: "Inv", text: "PDF", attachments: ["inv.pdf"], sent: true)])
    #expect(MailSkill.sinkItems("garbage\(fs)x") == nil)
}

/// A failed script says what to do next; a send that may have gone never says to try again.
@Test func aMailScriptFailureSaysWhatToDo() {
    let denied = AutomationAccess.missingLine(.automation(app: "Mail"), status: .denied)!
    let send: [(ChildResult, SkillResult)] = [
        (.exited(0, "sent\n"), .done("sent the draft to sam@example.com")),
        (.exited(1, "execution error: Not authorized to send Apple events to Mail. (-1743)"), .failed(denied)),
        (.exited(1, "execution error: no draft (9201)"), .failed(MailSkill.goneLine)),
        (.exited(1, "execution error: changed (9202)"), .failed("the draft isn't to sam@example.com anymore: not sent")),
        (.timedOut, .failed(MailSkill.sendTimeoutLine)),
    ]
    for (r, want) in send { #expect(MailSkill.sendOutcome(r, to: "sam@example.com") == want, "\(r)") }
    #expect(!MailSkill.sendTimeoutLine.contains("again"))
    let draft: [(ChildResult, String)] = [
        (.exited(1, "execution error: nothing selected (9101)"), "select the email to reply to in Mail first"),
        (.exited(1, "execution error: x (-1743)"), denied),
        (.exited(0, "not a record"), "couldn't make the draft (error 0)"),
    ]
    for (r, want) in draft {
        guard case .failure(let f) = MailSkill.draftOutcome(r) else { Issue.record("\(r)"); continue }
        #expect(f.line == want)
    }
}
