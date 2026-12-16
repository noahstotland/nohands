import Testing
import Foundation
@testable import NoHandsCore

private func json(_ data: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:] }

private func firstTurn(goal: String, app: String, memory: [String]) -> Conversation {
    var r = StepRequest(goal: goal, step: 1, maxSteps: 12, history: [],
                        observation: ScreenObservation(app: app, mode: .command, elements: [ObservedElement(number: 1, role: "AXButton", title: "Send")]))
    r.memory = memory
    var convo = Conversation()
    convo.setPending(ConversationTurns.first(r))
    return convo
}

@Test func theAgentPromptIsOneStableStringPerHarnessWithNothingPerRequest() {
    // Two different tasks on two different screens, then a warm-up: the system block (and the tools) must be the
    // same bytes every time, and none of the request's own text may reach it.
    let tasks = [firstTurn(goal: "reply to emily that I am late", app: "Messages", memory: ["emily is Emily Benchley"]),
                 firstTurn(goal: "what is on my calendar friday", app: "Calendar", memory: [])]
    for harness in [HarnessKind.native, .agentDesktop] {
        let builder = ConversationRequestBuilder(model: "claude-opus-5-5", effort: "low", harness: harness, agent: .agent)
        let bodies = tasks.map { json(builder.body($0)) } + [json(builder.warmUpBody())]
        let systems = bodies.map { (($0["system"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }
        #expect(Set(systems).count == 1 && systems[0] == AgentPrompt.system(for: harness), "\(harness)")
        #expect(bodies.allSatisfy { ($0["system"] as? [[String: Any]])?.first?["cache_control"] != nil })
        for leak in ["emily that I am late", "Benchley", "calendar friday", "App: ", "Messages   Window", "2026"] {
            #expect(!systems[0].contains(leak), "\(harness): \(leak)")
        }
        // The writing rule is included by reference, once: `ComposeContract.rule` stays its only source.
        #expect(systems[0].components(separatedBy: ComposeContract.rule).count == 2)
        // Not cut from the small-model prompt.
        #expect(!systems[0].contains("Emit the fewest actions") && !systems[0].contains(IntentSchema.harnessRules))
    }
    #expect(AgentPrompt.system(for: .agentDesktop) == AgentPrompt.system(for: .native) + "\n\n" + AgentPrompt.desktop)
}

@Test func onlyTheSystemTextAndToolsDifferBetweenTheHarnessesAndClassicIsTheDefault() throws {
    let convo = firstTurn(goal: "open mail", app: "Safari", memory: [])
    let classic = json(ConversationRequestBuilder(model: "m", effort: "low", harness: .native).body(convo))
    let agent = json(ConversationRequestBuilder(model: "m", effort: "low", harness: .native, agent: .agent).body(convo))
    for key in Set(classic.keys).union(agent.keys) where key != "system" && key != "tools" {
        #expect((classic[key] as? NSObject) == (agent[key] as? NSObject), "\(key)")
    }
    // (json, harness in effect): lenient, unknown or mistyped values are classic.
    let table: [(String, AgentHarness)] = [
        ("{}", .classic), (#"{"agentHarness":"agent"}"#, .agent), (#"{"agentHarness":"classic"}"#, .classic),
        (#"{"agentHarness":"new"}"#, .classic), (#"{"agentHarness":true}"#, .classic),
    ]
    for (text, harness) in table {
        #expect(try AppConfig.load(from: Data(text.utf8), environment: [:]).agentHarness == harness, "\(text)")
    }
}
