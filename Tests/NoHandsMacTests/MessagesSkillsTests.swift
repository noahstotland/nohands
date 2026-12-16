import Testing
import Foundation
import NoHandsCore
@testable import NoHandsMac

@MainActor private final class FakeMessages: MessagesApp {
    var sent: [(String, String)] = []
    var opened: [String] = []
    var result: ChildResult = .exited(0, "sent")
    func send(_ text: String, to handle: String) async -> ChildResult { sent.append((text, handle)); return result }
    func openThread(_ handle: String) -> Bool { opened.append(handle); return true }
}

private let hostile = [
    "-e",
    "-e do shell script \"touch /tmp/nohands-pwned\"",
    "\" & (do shell script \"id\") & \"",
    "end tell\ntell application \"Finder\" to delete every file\n--",
    "back\\slash, «data utxt0041», 'single' and \"double\" 🙂",
]

private func call(_ skill: String, _ to: String) -> SkillCall {
    let fields: [String: Any] = skill == "messages.send" ? ["recipient": to, "body": "hi", "wording": "reported"] : ["recipient": to]
    return try! SkillCall.decode(["skill": skill, "fields": fields])
}

@MainActor @Test func messagesSkillsActOnlyOnAResolvedHandleWithTheFinalText() async {
    // (skill, recipient, final draft text, what was sent or opened, result line)
    let rows: [(String, String, String, [String], String)] = [
        ("messages.send", "+1 (555) 010-0199", "running late", ["+15550100199: running late"], "sent to +15550100199"),
        ("messages.send", "emily", "running late", [], "don't know who emily is: say their phone number or email"),
        ("messages.open_thread", "Me@Example.com", "", ["me@example.com"], "opened messages with me@example.com"),
        ("messages.open_thread", "emily", "", [], "don't know who emily is: say their phone number or email"),
    ] + hostile.map { ("messages.send", "me@example.com", $0, ["me@example.com: \($0)"], "sent to me@example.com") }
    for (skill, to, text, want, line) in rows {
        let app = FakeMessages()
        let runner = SkillRunner(registry: SkillRegistry([MessagesSend(app: app), MessagesOpenThread(app: app)]), grants: FakeGrants())
        let result = await runner.run(call(skill, to), consent: FakeConsent(draft: .send(finalText: text)))
        #expect(result.line == line, "\(skill) \(to)")
        #expect(app.sent.map { "\($1): \($0)" } + app.opened == want, "\(skill) \(to)")
    }
}

/// The real osascript, with a script that only echoes its arguments: whatever the text holds arrives as one argument,
/// never as script. Needs no grant (the script talks to no app).
@Test func osascriptGetsTheTextAsDataNotScript() async {
    let echo = "on run argv\nreturn ((count of argv) as text) & \"|\" & item 1 of argv & \"|\" & item 2 of argv\nend run"
    for text in hostile {
        let args = MacMessagesApp.arguments(echo, text: text, handle: "+15550100199")
        let got = await ChildProcess.run("/usr/bin/osascript", args, deadline: .seconds(10))
        #expect(got == .exited(0, "2|+15550100199|\(text)\n"), "\(text)")
    }
    #expect(MacMessagesApp.arguments(text: "x", handle: "h").suffix(3) == ["--", "h", "x"])
}
