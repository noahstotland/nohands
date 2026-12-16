import Testing
import Foundation
@testable import NoHandsCore

private func answer(_ json: String, offered: [String] = ["new tab"]) throws -> RouterResult {
    try RouterRequest(say: "x", app: "Finder", candidates: offered).decode(json)
}

@Test func whatRunsFollowsTheRoutersAnswerAndReportedSpeechWaitsForTheWriter() throws {
    let send = SkillCall(name: "messages.send", fields: ["recipient": .text("sam"), "body": .text("I'm late"), "wording": .text("reported")])
    let rows: [(String, RouterStep)] = [
        (#"{"route":"skill","skill":"app.open","fields":{"app":"Notes"}}"#, .runSkill(SkillCall(name: "app.open", fields: ["app": .text("Notes")]))),
        (#"{"route":"skill","skill":"messages.send","fields":{"recipient":"sam","body":"I'm late","wording":"reported"}}"#,
         .write(body: "I'm late", wording: "reported", call: send)),   // the router never writes the message
        (#"{"route":"skill","skill":"messages.send","fields":{"recipient":"sam","body":"I'm late","wording":"literal"}}"#,
         .runSkill(send.replacing("wording", with: "literal"))),
        (#"{"route":"skill","skill":"messages.send","fields":{"recipient":"","body":"I'm late","wording":"literal"}}"#,
         .tell("say who it's for")),                                    // never a guessed recipient
        (#"{"route":"write_only","fields":{"body":"thanks","wording":"literal"}}"#, .write(body: "thanks", wording: "literal", call: nil)),
        (#"{"route":"command","command":"new tab"}"#, .runCommand("new tab")),
        (#"{"route":"not_supported","reason":"no skill deletes mail"}"#, .tell(RouterStep.notSupportedLine)),
        (#"{"route":"ignore"}"#, .nothing),
        // A chain (L4): the router only says so, a second call plans it; a planned chain with a gap asks for it.
        (#"{"route":"chain"}"#, .planChain),
        (#"{"route":"chain","steps":[{"skill":"clipboard.read","fields":{}},{"skill":"messages.send","fields":{"body":{"from":1},"wording":"literal"}}]}"#,
         .tell("say who it's for")),
        (#"{"route":"chain","steps":[{"skill":"clipboard.read","fields":{}},{"skill":"fax.send","fields":{}}]}"#,
         .tell(RouterStep.refusedLine("step 2: no skill called fax.send"))),
    ]
    for (json, want) in rows { #expect(RouterStep.from(try answer(json)) == want, "\(json)") }
    // A skill that is only a step is never a route of its own.
    #expect(throws: ModelAnswerError.invalid("files.find is only a step of a chain")) {
        try answer(#"{"route":"skill","skill":"files.find","fields":{"type":"pdf"}}"#)
    }
}

@Test func theGrammarOffersCloseCommandsNeverAStopAndNoneForLongRequests() {
    let grammar = CommandGrammar(packs: PackSet([]))
    // (heard, a phrase that must be offered, a phrase that must not)
    let rows: [(String, String?, String?)] = [
        ("new tap", "new tab", nil),
        ("scroll town", "scroll down", nil),
        ("go bak", "go back", nil),
        ("stap", nil, "stop"),
        ("can you tell sam that I will be there at the usual time tonight", nil, nil),
    ]
    for (heard, offered, refused) in rows {
        let got = grammar.routerCandidates(heard, frontmost: nil)
        #expect(got.count <= RouterRequest.maxCandidates, "\(heard)")
        if let offered { #expect(got.contains(offered), "\(heard): \(got)") }
        if let refused { #expect(!got.contains(refused), "\(heard): \(got)") }
        if offered == nil, refused == nil { #expect(got.isEmpty, "\(heard): \(got)") }
        #expect(!got.contains { StopWords.isStop($0) }, "\(heard): \(got)")
    }
}

@Test func theRouterIsTheLocalDefaultAndTheClassicLoopStaysBehindLocalTasks() throws {
    // (config JSON, effective backend for an install with no key, router used)
    let rows: [(String, Bool)] = [
        (#"{}"#, true),
        (#"{"localTasks":"experimental"}"#, false),
        (#"{"localTasks":"router"}"#, true),
        (#"{"localTasks":7}"#, true),                                       // a wrong type keeps the default
        (#"{"localTasks":"router","intentBackend":"claude","anthropicAPIKey":"k"}"#, false),   // Claude keeps its loop
        (#"{"intentBackend":"off"}"#, false),
    ]
    for (json, router) in rows {
        let c = try AppConfig.load(from: Data(json.utf8), environment: [:])
        #expect(LoopChooser.useRouter(c.localTasks, backend: c.effectiveBackend) == router, "\(json)")
    }
}
