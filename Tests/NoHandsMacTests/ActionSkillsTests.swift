import Testing
import Foundation
import NoHandsCore
@testable import NoHandsMac

private func call(_ skill: String, _ fields: [String: Any] = [:]) -> SkillCall {
    try! SkillCall.decode(["skill": skill, "fields": fields])
}

@MainActor private func rig() -> (ActionExecutor, FakeElements, FakeClipboard) {
    let e = FakeElements(), c = FakeClipboard()
    e.front = "Safari"
    e.apps = ["Safari", "Spotify", "Messages"]
    let skills = SkillRunner(registry: SkillRegistry(ActionSkill.all), grants: FakeGrants())
    let x = ActionExecutor(input: FakeInput(), ax: e, overlay: FakeOverlay(), config: AppConfig(), frontTimeout: .milliseconds(20),
                           windowTimeout: .milliseconds(20), clipboard: c, menus: FakeMenus([]), skills: skills)
    return (x, e, c)
}

/// An adapted skill runs on the executor's own action path: it does what the action does, and every check on that
/// path (the clipboard rule, the bench fence, a missing app) refuses it with the line the action gets.
@MainActor @Test func anAdaptedSkillRunsOnTheActionPathWithItsChecks() async {
    // (name, setup, skill call, the same request as an action, the skill's result line, the action's failure)
    let rows: [(String, @MainActor (ActionExecutor, FakeElements, FakeClipboard) -> Void, SkillCall, Action, String, String?)] = [
        ("clipboard read", { _, _, c in c.text = "hello" }, call("clipboard.read"), .readClipboard, "read the clipboard", nil),
        ("concealed clipboard", { _, _, c in c.marks = ["org.nspasteboard.ConcealedType"] }, call("clipboard.read"), .readClipboard,
         ClipboardPrivacy.withheldLine, ClipboardPrivacy.withheldLine),
        ("clipboard set", { _, _, _ in }, call("clipboard.set", ["text": "445 221"]), .clipboardSet("445 221"), "copied to the clipboard", nil),
        ("open an app", { _, _, _ in }, call("app.open", ["app": "Spotify"]), .openApp("Spotify"), "opened Spotify", nil),
        ("no such app", { _, _, _ in }, call("app.open", ["app": "Nope"]), .openApp("Nope"), "no app named Nope", "no app named Nope"),
        ("bench fence", { x, _, _ in x.benchFence = true }, call("app.open", ["app": "Messages"]), .openApp("Messages"),
         "the bench doesn't open Messages: use a skill", "the bench doesn't open Messages: use a skill"),
        ("open a site", { _, _, _ in }, call("browser.open", ["url": "example.com"]),
         .openURL(URL(string: "https://example.com")!, app: nil), "opened the site", nil),
    ]
    for (name, setup, skill, action, line, actionFailure) in rows {
        let (x, e, c) = rig()
        setup(x, e, c)
        let result = await x.skills.run(skill, consent: nil)
        #expect(result.line == line, "\(name)")
        let (y, f, d) = rig()
        setup(y, f, d)
        #expect(await y.execute([action]) == actionFailure, "\(name)")
        #expect(c.writes == d.writes && e.opened.map(\.url) == f.opened.map(\.url), "\(name)")
    }
    let (x, _, c) = rig()
    c.text = "hello"
    #expect(await x.skills.run(call("clipboard.read"), consent: nil) == .value(.text("hello"), line: "read the clipboard"))
}
