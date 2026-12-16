import Testing
import Foundation
import CoreGraphics
import CryptoKit
@testable import NoHandsCore

// The local prompts and the classic Claude requests, pinned byte for byte (plan A1). A change to one of these is a
// change to what a model sees today: make it on purpose, in its own ticket, and update the hash there. The agent
// harness (`agentHarness` `agent`) is free to change; with the key at its default nothing here moves.

private let shot = StepScreenshot(jpeg: Data([1, 2, 3]), imageSize: CGSize(width: 800, height: 500),
                                  windowFrame: CGRect(x: 0, y: 0, width: 800, height: 500), app: "Safari")

private func screen(_ step: Int, vision: VisionInput? = nil) -> StepRequest {
    var r = StepRequest(goal: "reply to emily that I am late", step: step, maxSteps: 12, history: [],
                        observation: ScreenObservation(app: "Messages", mode: .command,
                                                       elements: [ObservedElement(number: 1, role: "AXButton", title: "Send")]),
                        vision: vision)
    r.memory = ["emily is Emily Benchley"]
    return r
}

/// A task's requests as the classic conversation loop sends them: the first turn with a picture, a results turn, and the warm-up.
private func conversation(_ builder: ConversationRequestBuilder) -> [Data] {
    var convo = Conversation()
    convo.setPending(ConversationTurns.first(screen(1, vision: .image(shot))))
    let first = builder.body(convo)
    convo.commit(reply: [#"{"type":"thinking","thinking":"","signature":"sig"}"#,
                         #"{"type":"tool_use","id":"t1","name":"act","input":{"kind":"show_labels"}}"#])
    convo.setPending(ConversationTurns.results([ToolResult(id: "t1", text: "ok")], request: screen(2)))
    return [first, builder.body(convo), builder.warmUpBody()]
}

private func hash(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined().prefix(16).description }
private func hash(_ s: String) -> String { hash(Data(s.utf8)) }

@Test func theLocalPromptsAndTheClassicClaudeRequestsDoNotMove() throws {
    let context = IntentContext(frontmostApp: "Safari", mode: .command, labeledElements: [(1, "Inbox")])
    let pinned: [(String, String, String)] = [
        ("IntentSchema.systemPrompt", hash(IntentSchema.systemPrompt), "96eb0e3bbce88e0c"),
        ("IntentSchema.systemPrompt agent-desktop", hash(IntentSchema.systemPrompt(for: .agentDesktop)), "2b6e1466affc1b8d"),
        ("local step body", hash(try OllamaRequestBuilder(model: "m").body(transcript: "open mail", context: context)), "b8fdc3eb6691e49c"),
        ("router", hash(RouterPrompt.prompt(say: "text sam I'm late", app: "Safari", candidates: ["new tab"]).ollamaBody(model: "m")), "48b1b1d0bf656e6b"),
        ("chain", hash(ChainPrompt.prompt(say: "email the pdf to sam", app: "Finder").ollamaBody(model: "m")), "fe11b496b9b47171"),
        ("writer", hash(Writer.prompt(request: "I am late", recipient: "Emily", turns: []).ollamaBody(model: "m")), "5ab4bf1533211a70"),
        ("answer", hash(AnswerPrompt.prompt(question: "what is on the clipboard", skill: "clipboard.read",
                                            result: .value(.text("hello"), line: "read the clipboard")).ollamaBody(model: "m")), "f2aa66061d458d20"),
        ("short task", hash(ShortTaskPrompt.prompt(request: "show the sidebar", app: "Notes", done: [], candidates: []).ollamaBody(model: "m")), "a51f07f43845473d"),
        ("classic claude step", hash(try ClaudeRequestBuilder(model: "m", effort: "low").body(transcript: "open mail", context: context)), "750844c7e4fbd5b3"),
        ("classic claude step, vision", hash(try ClaudeRequestBuilder(model: "m", effort: "low", vision: true).body(request: screen(1, vision: .image(shot)))), "ae8c94d5d3d409b6"),
    ]
    // The classic conversation loop's requests, recorded before the agent harness existed: the default and an explicit
    // `classic` must both send them unchanged.
    let recorded: [HarnessKind: [String]] = [
        .native: ["8463a88d573b3d55", "1b8eeb2af7402a9c", "c4b42e92a392fae0"],
        .agentDesktop: ["1ad63215b86d9765", "2504714aad7c2d8f", "6188adc1adbdf66d"],
    ]
    var bodies: [(String, String, String)] = []
    for (harness, expected) in recorded {
        for builder in [ConversationRequestBuilder(model: "claude-haiku-5-5", effort: "low", harness: harness),
                        ConversationRequestBuilder(model: "claude-haiku-5-5", effort: "low", harness: harness, agent: .classic)] {
            for (i, name) in ["first turn", "results turn", "warm-up"].enumerated() {
                bodies.append(("conversation \(harness.rawValue) \(name)", hash(conversation(builder)[i]), expected[i]))
            }
        }
    }
    for (name, actual, expected) in pinned + bodies {
        #expect(actual == expected, "\(name): \(actual)")
    }
}
