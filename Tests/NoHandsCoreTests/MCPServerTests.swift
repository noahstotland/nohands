import Testing
import Foundation
@testable import NoHandsCore

private let server = MCPServer(version: "1.0")

private func json(_ line: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
}

private func call(_ tool: String, _ arguments: String, on s: MCPServer = server) -> MCPStep {
    s.handle(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#)
}

@Test func theServerAnswersJSONRPCAndNeverRepliesToANotification() throws {
    // (line, the reply's error code, or nil for a result; nil reply: write nothing)
    let rows: [(String, Int??)] = [
        (#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#, .some(nil)),
        (#"{"jsonrpc":"2.0","id":"a","method":"ping"}"#, .some(nil)),
        (#"{"jsonrpc":"2.0","id":2,"method":"resources/list"}"#, -32601),
        (#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"#, -32700),
        (#"[{"jsonrpc":"2.0","id":4,"method":"ping"}]"#, -32600),
        (#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, nil),
        (#"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"app__open","arguments":{"app":"Notes"}}}"#, nil),
        ("", nil),
    ]
    for (line, expected) in rows {
        guard case .reply(let out) = server.handle(line) else { #expect(expected == nil, "\(line)"); continue }
        let reply = json(out)
        #expect(reply["jsonrpc"] as? String == "2.0")
        #expect(expected != nil, "\(line) should get no reply")
        #expect((reply["error"] as? [String: Any])?["code"] as? Int == expected ?? nil, "\(line)")
    }
    guard case .reply(let out) = server.handle(rows[0].0) else { Issue.record("no initialize reply"); return }
    let result = try #require(json(out)["result"] as? [String: Any])
    #expect(result["protocolVersion"] as? String == "2025-03-26")
    #expect((result["serverInfo"] as? [String: Any])?["name"] as? String == "nohands")
    #expect((result["capabilities"] as? [String: Any])?["tools"] != nil)
}

@Test func onlyClassNoneSkillsOtherThanShortcutsAreListed() throws {
    guard case .reply(let out) = server.handle(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#) else { Issue.record("no reply"); return }
    let tools = try #require((json(out)["result"] as? [String: Any])?["tools"] as? [[String: Any]])
    let names = Set(tools.compactMap { $0["name"] as? String })
    #expect(names.isSuperset(of: ["parse", "run_phrase", "observe", "app__open", "calendar__create", "messages__open_thread"]))
    for skill in SkillCatalog.all {
        let listed = names.contains(SkillSchema.toolName(skill))
        #expect(listed == (skill.consequence == .none && skill.name != "shortcuts.run"), "\(skill.name)")
    }
    #expect(tools.allSatisfy { $0["inputSchema"] is [String: Any] })
}

@Test func callsThatNeedConsentAContactLookupOrAnUnofferedSkillAreRefused() {
    let askFirst = MCPServer(version: "1", policy: SkillPolicy(byClass: [.none: .ask]))
    // (tool, arguments, server, what the step must be: "work", "refused" (an error result) or a JSON-RPC error code)
    let rows: [(String, String, MCPServer, String)] = [
        ("app__open", #"{"app":"Notes"}"#, server, "work"),
        ("app__open", #"{"app":"Notes"}"#, askFirst, "refused"),                     // the policy wants a yes
        ("messages__send", #"{"recipient":"+15550100199","body":"hi","wording":"literal"}"#, server, "-32602"),
        ("shortcuts__run", #"{"name":"Send All"}"#, server, "-32602"),
        ("contacts__find", #"{"name":"emily"}"#, server, "-32602"),
        ("messages__open_thread", #"{"recipient":"emily"}"#, server, "refused"),   // a name would need Contacts
        ("messages__open_thread", #"{"recipient":"+1 555 010 0199"}"#, server, "work"),
        ("mail__draft", #"{"recipient":"sam","body":"hi","wording":"literal"}"#, server, "refused"),
        ("app__open", #"{"app":"Notes","url":"x"}"#, server, "refused"),
        ("run_phrase", #"{"phrase":"empty trash"}"#, server, "refused"),           // asks first
        ("run_phrase", #"{"phrase":"open safari"}"#, server, "work"),
        ("observe", "{}", server, "work"),
    ]
    for (tool, arguments, s, expected) in rows {
        switch call(tool, arguments, on: s) {
        case .work: #expect(expected == "work", "\(tool) \(arguments)")
        case .none: Issue.record("no reply to \(tool)")
        case .reply(let out):
            let reply = json(out)
            if let code = (reply["error"] as? [String: Any])?["code"] as? Int {
                #expect(expected == String(code), "\(tool) \(arguments)")
            } else {
                #expect(expected == "refused" && (reply["result"] as? [String: Any])?["isError"] as? Bool == true, "\(tool) \(arguments)")
            }
        }
    }
}

@Test func aSkillResultNeverCarriesWhatItFound() {
    let found = SkillCandidate(id: "1", label: "Emily Benchley", handles: [SkillHandle(.phone, "+15550100199")])
    let rows: [SkillResult] = [
        .done("checked off Emily Benchley's birthday"), .value(.candidates([found]), line: "1 contact"),
        .needsChoice("which Emily?", options: [found, found]),
    ]
    for result in rows {
        let text = MCPServer.status(result, skill: "reminders.complete").text
        #expect(!text.contains("Emily") && !text.contains("555"), "\(text)")
    }
}
