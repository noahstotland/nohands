import Testing
import Foundation
import CoreGraphics
@testable import NoHandsCore

private let labels: [Int: UIElementInfo] = [
    1: UIElementInfo(id: 1, frame: CGRect(x: 10, y: 10, width: 200, height: 20), title: "Message", role: "AXTextField", states: ["focused"]),
    2: UIElementInfo(id: 2, frame: CGRect(x: 220, y: 10, width: 40, height: 20), title: "Send", role: "AXButton", states: []),
]

/// What every guard that reads an `Action` decides about it, for `goal`.
private struct Decisions: Equatable {
    var shortcut: String?
    var held: String?
    var typed: [Action]
    var skill: SkillDecision?
    init(_ action: Action, goal: String) {
        shortcut = ShortcutGuard.blocked([action], goal: goal)
        held = IrreversibleGuard.held([action], labels: labels, goal: goal, app: "Messages")
        typed = TypedAddressGuard.rewrite([action], goal: goal)
        if case .skill(let call) = action { skill = SkillGuard.decide(call) }
    }
}

@Test func everyAgentToolDecodesToTheClassicActionAndGetsTheSameGuardDecision() throws {
    // (tool, input, the equivalent classic act payload, the goal, what the guards must say: blocked or held, or nil)
    let table: [(String, String, String, String, String?)] = [
        ("click", #"{"number":2}"#, #"{"kind":"click","target_kind":"label","target_number":2}"#, "open the thread", "send"),
        ("click", #"{"number":2}"#, #"{"kind":"click","target_kind":"label","target_number":2}"#, "send it", nil),
        ("click", #"{"x":30,"y":40,"button":"right","count":2}"#, #"{"kind":"click","target_kind":"point","x":30,"y":40,"button":"right","count":2}"#, "open it", nil),
        ("type_text", #"{"text":"hello"}"#, #"{"kind":"type_text","text":"hello"}"#, "type hello", nil),
        ("type_text", #"{"text":"hello","into":1}"#, #"{"kind":"type_into","target_kind":"label","target_number":1,"text":"hello"}"#, "type hello", nil),
        ("type_text", #"{"text":"hi\n"}"#, #"{"kind":"type_text","text":"hi\n"}"#, "type hi", "send"),
        ("type_text", #"{"text":"youtube.com"}"#, #"{"kind":"type_text","text":"youtube.com"}"#, "open youtube", nil),
        ("set_value", #"{"number":1,"value":"late"}"#, #"{"kind":"set_value","target_kind":"label","target_number":1,"value":"late"}"#, "say late", nil),
        ("set_value", #"{"number":1,"value":""}"#, #"{"kind":"set_value","target_kind":"label","target_number":1,"value":""}"#, "clear it", nil),
        ("select_option", #"{"number":1,"option":"PDF"}"#, #"{"kind":"select","target_kind":"label","target_number":1,"option":"PDF"}"#, "pick pdf", nil),
        ("set_state", #"{"number":2,"state":"focused"}"#, #"{"kind":"focus","target_kind":"label","target_number":2}"#, "focus it", "send"),
        ("set_state", #"{"number":1,"state":"checked"}"#, #"{"kind":"check","target_kind":"label","target_number":1}"#, "check it", nil),
        ("scroll", #"{"direction":"down","amount":3}"#, #"{"kind":"scroll","direction":"down","amount":3}"#, "scroll", nil),
        ("scroll", #"{"direction":"up","number":1}"#, #"{"kind":"scroll_element","target_kind":"label","target_number":1,"direction":"up"}"#, "scroll", nil),
        ("scroll", #"{"to_text":"Pricing"}"#, #"{"kind":"find","target_name":"Pricing"}"#, "find pricing", nil),
        ("press_key", #"{"key":"q","modifiers":["command"]}"#, #"{"kind":"press_key","key":"q","modifiers":["command"]}"#, "open mail", "blocked"),
        ("press_key", #"{"key":"q","modifiers":["command"]}"#, #"{"kind":"press_key","key":"q","modifiers":["command"]}"#, "quit it", nil),
        ("press_key", #"{"key":"return"}"#, #"{"kind":"press_key","key":"return"}"#, "open it", "send"),
        ("press_key", #"{"key":"return"}"#, #"{"kind":"press_key","key":"return"}"#, "send it", nil),
        ("menu_item", #"{"path":"File > Close Window"}"#, #"{"kind":"menu_item","target_name":"File > Close Window"}"#, "open mail", "blocked"),
        ("menu_item", #"{"path":"Message > Send"}"#, #"{"kind":"menu_item","target_name":"Message > Send"}"#, "open mail", "send"),
        ("window", #"{"action":"place","placement":"left_half"}"#, #"{"kind":"move_window","placement":"left_half"}"#, "snap left", nil),
        ("window", #"{"action":"minimize","app":"Safari"}"#, #"{"kind":"window","window_action":"minimize","app_name":"Safari"}"#, "hide safari", nil),
        ("window", #"{"action":"close_tab","number":2}"#, #"{"kind":"close_tab","target_number":2}"#, "close that tab", nil),
        ("wait", #"{"ms":500}"#, #"{"kind":"wait","ms":500}"#, "wait", nil),
        ("wait", #"{"until":"media_playing","timeout_ms":8000}"#, #"{"kind":"wait","wait_for":"media_playing","timeout_ms":8000}"#, "play it", nil),
        ("read", #"{"source":"page"}"#, #"{"kind":"read_page"}"#, "what does it say", nil),
        ("read", #"{"source":"element","number":1}"#, #"{"kind":"read_value","target_kind":"label","target_number":1}"#, "read it", nil),
        ("read", #"{"source":"notifications"}"#, #"{"kind":"read_notifications"}"#, "any notifications", nil),
        ("read", #"{"source":"clipboard"}"#, #"{"kind":"skill","skill":"clipboard.read"}"#, "what did I copy", nil),
        ("read", #"{"source":"tabs"}"#, #"{"kind":"skill","skill":"browser.tab_list"}"#, "which tabs", nil),
        ("read", #"{"source":"thread","person":"emily"}"#, #"{"kind":"skill","skill":"messages.read_thread","fields":{"recipient":"emily"}}"#, "what did emily say", nil),
        ("messages__send", #"{"recipient":"emily","body":"I'm late","wording":"reported"}"#,
         #"{"kind":"skill","skill":"messages.send","fields":{"recipient":"emily","body":"I'm late","wording":"reported"}}"#, "tell emily I'm late", nil),
        ("app__quit", #"{"app":"Safari"}"#, #"{"kind":"skill","skill":"app.quit","fields":{"app":"Safari"}}"#, "open mail", "blocked"),
        ("shortcuts__run", #"{"name":"Morning"}"#, #"{"kind":"skill","skill":"shortcuts.run","fields":{"name":"Morning"}}"#, "run morning", nil),
    ]
    for (tool, input, classic, goal, expected) in table {
        let agent = AgentTools.decode(name: tool, input: input)
        #expect(agent == ConversationCall.decode(name: ConversationTools.act, input: classic), "\(tool) \(input)")
        guard case .act(let action, _) = agent else { Issue.record("\(tool) \(input): \(agent)"); continue }
        guard case .act(let old, _) = ConversationCall.decode(name: ConversationTools.act, input: classic) else { continue }
        let decided = Decisions(action, goal: goal)
        #expect(decided == Decisions(old, goal: goal), "\(tool) \(input)")
        switch expected {
        case "blocked"?: #expect(decided.shortcut != nil, "\(tool) \(input)")
        case let verb?: #expect(decided.held?.contains(verb) == true, "\(tool) \(input): \(decided.held ?? "-")")
        case nil: #expect(decided.shortcut == nil && decided.held == nil, "\(tool) \(input)")
        }
    }
    // The skill guard sees the same call: a send with a body shows its draft whichever tool asked.
    if case .act(.skill(let call), _) = AgentTools.decode(name: "messages__send", input: #"{"recipient":"emily","body":"hi","wording":"literal"}"#),
       case .showDraft = SkillGuard.decide(call) {} else { Issue.record("messages.send must show its draft") }
    // The terminal tools are the classic ones.
    for (tool, input) in [("done", #"{"summary":"Sent"}"#), ("stuck", #"{"reason":"no"}"#), ("ask_user", #"{"question":"Which?"}"#), ("answer", #"{"text":"Friday"}"#)] {
        #expect(AgentTools.decode(name: tool, input: input) == ConversationCall.decode(name: tool, input: input))
    }
}

@Test func anyCallThatDoesNotFitItsToolIsRejectedWithAReasonAndNeverRuns() {
    // (tool, input, the reason)
    let table: [(String, String, String)] = [
        ("act", #"{"kind":"click","target_kind":"label","target_number":2}"#, "unknown tool"),
        ("browser__page_text", "{}", "unknown tool"),            // folded into read
        ("files__find", #"{"name":"invoice"}"#, "unknown tool"),  // a chain step only
        ("click", "[1,2]", "input was not a JSON object"),
        ("click", #"{"number":2,"x"#, "input was not a JSON object"),   // cut off mid-stream
        ("click", "{}", "click needs number, or x and y"),
        ("click", #"{"number":2,"x":1,"y":1}"#, "click needs number, or x and y"),
        ("click", #"{"number":"2"}"#, "number of click has the wrong type"),
        ("click", #"{"number":2.5}"#, "number of click has the wrong type"),
        ("click", #"{"number":true}"#, "number of click has the wrong type"),
        ("click", #"{"number":2,"target_kind":"point"}"#, "click has no field target_kind"),
        ("click", #"{"number":0}"#, "click could not be read"),
        ("type_text", #"{"into":1}"#, "type_text needs text"),
        ("press_key", #"{"key":"hyper"}"#, "key of press_key is not one of its values"),
        ("press_key", #"{"key":"q","modifiers":["meta"]}"#, "modifiers of press_key is not one of its values"),
        ("set_state", #"{"number":1,"state":"on"}"#, "state of set_state is not one of its values"),
        ("scroll", #"{"direction":"down","to_text":"Pricing"}"#, "scroll takes to_text alone, or a direction"),
        ("window", #"{"action":"minimize","placement":"left_half"}"#, "window minimize takes no placement"),
        ("window", #"{"action":"close_tab"}"#, "window close_tab needs number"),
        ("wait", #"{"ms":500,"until":"menu"}"#, "wait takes ms alone, or until"),
        ("click", #"{"number":2,"expect":{"title":"x"}}"#, "unknown"),
        ("read", #"{"source":"thread"}"#, "read thread needs person"),
        ("read", #"{"source":"page","number":2}"#, "read page takes no other field"),
        ("messages__send", #"{"recipient":"emily"}"#, "messages.send needs body"),
        ("messages__send", #"{"recipient":"emily","body":"hi","wording":"loud"}"#, "wording of messages.send is not one of its values"),
        ("mail__draft", #"{"recipient":"a@b.c","body":"x","wording":"literal","attachment":"/etc/passwd"}"#, "comes only from an earlier step"),
    ]
    for (tool, input, reason) in table {
        guard case .rejected(let why) = AgentTools.decode(name: tool, input: input) else {
            Issue.record("\(tool) \(input) was not rejected"); continue
        }
        #expect(why.contains(reason), "\(tool) \(input): \(why)")
    }
}

@Test func theAgentToolListIsFixedTypedAndWithinTheDocumentedLimits() throws {
    let tools = try #require(AgentTools.definitions.foundationObject as? [[String: Any]])
    let names = tools.compactMap { $0["name"] as? String }
    #expect(names.count == tools.count && Set(names).count == names.count && names.count <= 40)
    #expect(names.allSatisfy { $0.range(of: "^[a-zA-Z0-9_-]{1,128}$", options: .regularExpression) != nil })
    #expect(!names.contains(ConversationTools.act))
    for tool in tools {
        let schema = tool["input_schema"] as? [String: Any] ?? [:]
        #expect(schema["additionalProperties"] as? Bool == false && tool["strict"] == nil && tool["eager_input_streaming"] as? Bool == true, "\(tool["name"]!)")
        #expect(((tool["description"] as? String)?.count ?? 0) > 40, "\(tool["name"]!)")
    }
    // Every offered skill maps back, and every catalog skill is reachable through a tool or `read`.
    for skill in SkillCatalog.all where !skill.stepOnly {
        #expect(names.contains(SkillSchema.toolName(skill)) || AgentTools.foldedIntoRead.contains(skill.name), "\(skill.name)")
    }
    // The same bytes every time: the tools are the head of the cached prefix.
    #expect(AgentTools.definitions.serialized == AgentTools.definitions.serialized)
    var convo = Conversation()
    convo.setPending([.object([("type", .string("text")), ("text", .string("hi"))])])
    let body = try #require(JSONSerialization.jsonObject(with: ConversationRequestBuilder(model: "m", effort: "low", harness: .native, agent: .agent).body(convo)) as? [String: Any])
    #expect((body["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == names && body["tool_choice"] == nil)
}
