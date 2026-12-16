import Testing
import Foundation
@testable import NoHandsCore

@Test func onlyAPhoneNumberOrEmailIsAResolvedRecipient() {
    let table: [(String, String?)] = [
        ("+1 (555) 010-0199", "+15550100199"),
        ("555.010.0199", "5550100199"),
        (" Emily.Benchley+x@Example.com ", "emily.benchley+x@example.com"),
        ("emily", nil),
        ("Emily Benchley", nil),
        ("Emily <emily@example.com>", nil),
        ("emily@example", nil),
        ("a\"b@example.com", nil),
        ("e@x.com?body=hi", nil),
        ("1+5550100199", nil),
        ("12345", nil),
        ("+1 555 010 0199 ext 4", nil),
        ("٥٥٥٠١٠٠١٩٩", nil),
        ("", nil),
    ]
    for (text, want) in table { #expect(MessagesSkill.handle(text) == want, "\(text)") }
}

@Test func theBenchGateSeesTheResolvedHandle() throws {
    let gate = AssistantSpec(kind: .compose, needs: ["messages.send"], sink: .messages("self"), result: AssistantResult(from: .sink))
    let me = SinkSettings(ownAddress: "+1 555 010 0199")
    func call(_ to: String) throws -> SkillCall {
        try SkillCall.decode(["skill": "messages.send", "fields": ["recipient": to, "body": "hi", "wording": "literal"]])
    }
    #expect(gate.refusal(MessagesSkill.effect(try call("+15550100199")), settings: me) == nil)
    #expect(gate.refusal(MessagesSkill.effect(try call("emily")), settings: me) != nil)
    #expect(gate.refusal(MessagesSkill.effect(try call("+15550100198")), settings: me) != nil)
}

@Test func aSendThatFailedOrMayHaveSentSaysWhatToDo() {
    let denied = AutomationAccess.missingLine(.automation(app: "Messages"), status: .denied)!
    let table: [(ChildResult, SkillResult)] = [
        (.exited(0, "sent\n"), .done("sent to +15550100199")),
        (.exited(1, "execution error: Not authorized to send Apple events to Messages. (-1743)"), .failed(denied)),
        (.exited(1, "execution error: no account (9001)"), .failed(MessagesSkill.noAccountLine)),
        (.exited(1, "execution error: Can’t get participant. (-1728)"), .failed("couldn't send the message (error -1728)")),
        // Messages may have taken the message before the deadline: never "say it again".
        (.timedOut, .failed(MessagesSkill.timeoutLine)),
        (.couldNotStart, .failed("couldn't send the message (error -1)")),
    ]
    for (result, want) in table { #expect(MessagesSkill.sendOutcome(result, handle: "+15550100199") == want, "\(result)") }
    #expect(!MessagesSkill.timeoutLine.contains("again"))
}
