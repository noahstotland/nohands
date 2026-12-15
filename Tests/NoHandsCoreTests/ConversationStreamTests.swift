import Testing
import Foundation
@testable import NoHandsCore

/// `data:` lines of one streamed reply, written from the documented event shapes. Each call's input is split in two
/// deltas; `thinking` adds a thinking block with a signature first.
func sseTurn(text: String? = nil, thinking: Bool = false, calls: [(id: String, name: String, input: String)],
             stop: String = "tool_use") -> [String] {
    func line(_ o: [String: Any]) -> String {
        "data: " + String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]), as: UTF8.self)
    }
    var out = ["event: message_start",
               line(["type": "message_start", "message": ["id": "msg_1", "usage": ["input_tokens": 40, "cache_read_input_tokens": 900,
                                                                                     "cache_creation_input_tokens": 120, "output_tokens": 1]]])]
    var i = 0
    if thinking {
        out += [line(["type": "content_block_start", "index": i, "content_block": ["type": "thinking", "thinking": ""]]),
                line(["type": "content_block_delta", "index": i, "delta": ["type": "thinking_delta", "thinking": "plan"]]),
                line(["type": "content_block_delta", "index": i, "delta": ["type": "signature_delta", "signature": "sig=="]]),
                line(["type": "content_block_stop", "index": i])]
        i += 1
    }
    if let text {
        out += [line(["type": "content_block_start", "index": i, "content_block": ["type": "text", "text": ""]]),
                line(["type": "content_block_delta", "index": i, "delta": ["type": "text_delta", "text": text]]),
                line(["type": "content_block_stop", "index": i])]
        i += 1
    }
    for c in calls {
        let half = c.input.index(c.input.startIndex, offsetBy: c.input.count / 2)
        out += [line(["type": "content_block_start", "index": i, "content_block": ["type": "tool_use", "id": c.id, "name": c.name, "input": [String: Any]()]]),
                line(["type": "content_block_delta", "index": i, "delta": ["type": "input_json_delta", "partial_json": String(c.input[..<half])]]),
                "event: ping", line(["type": "ping"]),
                line(["type": "content_block_delta", "index": i, "delta": ["type": "input_json_delta", "partial_json": String(c.input[half...])]]),
                line(["type": "content_block_stop", "index": i])]
        i += 1
    }
    out += [line(["type": "message_delta", "delta": ["stop_reason": stop], "usage": ["output_tokens": 77]]),
            line(["type": "message_stop"])]
    return out
}

private func run(_ lines: [String]) -> (released: [String], end: TurnEnd?, failed: StreamEvent?) {
    var stream = ConversationStream()
    var released: [String] = [], end: TurnEnd?, failed: StreamEvent?
    for l in lines {
        for e in stream.feed(l) {
            switch e {
            case .call(let c): released.append(c.id)
            case .end(let t): end = t
            case .failed: failed = e
            case .switched: released.append("|")
            }
        }
    }
    return (released, end, failed)
}

@Test func streamedRepliesReleaseOnlyCompleteCalls() {
    let click = #"{"kind":"click","target_kind":"label","target_number":3}"#
    let typed = #"{"kind":"type_text","text":"hi \"there\""}"#
    // (name, lines, released ids, held ids, stop reason, a fragment the echoed content must hold)
    let table: [(String, [String], [String], [String], String, String)] = [
        ("text then two calls", sseTurn(text: "Opening it.", calls: [("a", "act", click), ("b", "act", typed)]),
         ["a", "b"], [], "tool_use", #""input":{"kind":"click","target_kind":"label","target_number":3}"#),
        ("thinking keeps its signature", sseTurn(thinking: true, calls: [("a", "done", #"{"summary":"ok"}"#)]),
         ["a"], [], "tool_use", #"{"type":"thinking","thinking":"plan","signature":"sig=="}"#),
        ("malformed input goes back as {}", sseTurn(calls: [("a", "act", #"{"kind":"click","#)]),
         ["a"], [], "tool_use", #""name":"act","input":{}}"#),
        ("the call before max_tokens is held", sseTurn(calls: [("a", "act", click), ("b", "act", #"{"kind":"type_te"#)], stop: "max_tokens"),
         ["a"], ["b"], "max_tokens", #""id":"b""#),
        ("the call before a refusal is held", sseTurn(calls: [("a", "act", click)], stop: "refusal"),
         [], ["a"], "refusal", #""id":"a""#),
        ("end_turn releases the last call", sseTurn(calls: [("a", "stuck", #"{"reason":"no"}"#)], stop: "end_turn"),
         ["a"], [], "end_turn", #""name":"stuck""#),
    ]
    for (name, lines, released, held, stop, fragment) in table {
        let r = run(lines)
        #expect(r.released == released, "\(name)")
        #expect(r.end?.held.map(\.id) == held, "\(name)")
        #expect(r.end?.stopReason == stop, "\(name)")
        #expect(r.end?.content.contains { $0.contains(fragment) } == true, "\(name): \(r.end?.content ?? [])")
        #expect(r.end?.usage == ClaudeUsage(inputTokens: 40, cacheReadTokens: 900, cacheWriteTokens: 120, outputTokens: 77), "\(name)")
    }
}

@Test func aCallIsReleasedWhenTheNextBlockStartsNotAtItsOwnStop() {
    let lines = sseTurn(calls: [("a", "act", #"{"kind":"show_grid"}"#), ("b", "act", #"{"kind":"hide_overlay"}"#)])
    var stream = ConversationStream()
    var seen: [(line: Int, id: String)] = []
    for (i, l) in lines.enumerated() {
        for case .call(let c) in stream.feed(l) { seen.append((i, c.id)) }
    }
    let firstStop = lines.firstIndex { $0.contains("content_block_stop") }!
    let secondStart = lines.lastIndex { $0.contains("content_block_start") }!
    #expect(seen.map(\.id) == ["a", "b"])
    #expect(seen.first?.line == secondStart && secondStart > firstStop)
}

@Test func anErrorEventEndsTheStreamWithItsStatus() {
    let table: [(String, Int)] = [("overloaded_error", 529), ("rate_limit_error", 429), ("api_error", 500), ("invalid_request_error", 400),
                                  ("request_too_large", 413), ("authentication_error", 401), ("brand_new_error", 500)]
    for (kind, status) in table {
        let lines = Array(sseTurn(calls: []).prefix(2)) + [#"data: {"type":"error","error":{"type":"\#(kind)","message":"x"}}"#]
        #expect(run(lines).failed == .failed(status: status, kind: kind), "\(kind)")
    }
}

@Test func aServerSideFallbackVoidsTheDeclinedAttemptsBlocks() {
    func start(_ i: Int, _ block: String) -> String { #"data: {"type":"content_block_start","index":\#(i),"content_block":\#(block)}"# }
    func stop(_ i: Int) -> String { #"data: {"type":"content_block_stop","index":\#(i)}"# }
    func tool(_ i: Int, _ id: String, _ json: String) -> [String] {
        [start(i, #"{"type":"tool_use","id":"\#(id)","name":"act","input":{}}"#),
         #"data: {"type":"content_block_delta","index":\#(i),"delta":{"type":"input_json_delta","partial_json":\#(json)}}"#, stop(i)]
    }
    let lines = [start(0, #"{"type":"thinking","thinking":"x","signature":"s"}"#), stop(0)]
        + tool(1, "a", #""{\"kind\":\"show_grid\"}""#) + tool(2, "b", #""{\"kind\":\"type_te""#)
        + [start(3, #"{"from":{"model":"m1"},"to":{"model":"m2"},"type":"fallback"}"#), stop(3)]
        + tool(4, "c", #""{\"kind\":\"hide_overlay\"}""#)
        + [#"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#, #"data: {"type":"message_stop"}"#]
    let r = run(lines)
    #expect(r.released == ["a", "|", "c"])                            // b may be cut short: it never runs
    #expect(r.end?.calls.map(\.id) == ["c"] && r.end?.voided.map(\.id) == ["a"])
    #expect(r.end?.content.count == 2 && r.end?.content.first?.contains(#""type":"fallback""#) == true)
}

@Test func eventLinesSplitOnlyAtLineFeeds() {
    var lines = EventLines()
    let bytes = Array("data: {\"t\":\"a\u{2028}b\u{85}c\"}\r\n\ndata: x".utf8)
    var out = bytes.compactMap { lines.push($0) }
    if let last = lines.flush() { out.append(last) }
    #expect(out == ["data: {\"t\":\"a\u{2028}b\u{85}c\"}", "", "data: x"])
}
