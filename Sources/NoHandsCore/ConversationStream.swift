import Foundation

/// One complete tool call from a streamed reply. `input` is the raw JSON text the model wrote.
public struct ToolCall: Equatable, Sendable {
    public var id: String
    public var name: String
    public var input: String
    public init(id: String, name: String, input: String) { self.id = id; self.name = name; self.input = input }

    /// True when `input` parses as a JSON object; anything else is sent back as `{}` and answered as invalid.
    public var inputIsObject: Bool { (try? JSONSerialization.jsonObject(with: Data(input.utf8))) is [String: Any] }
}

/// How a streamed reply ended.
public struct TurnEnd: Equatable, Sendable {
    public var stopReason: String?
    /// The assistant content to send back, in order and unchanged (text, thinking with its signature, redacted
    /// thinking, tool use), each block serialized.
    public var content: [String]
    /// Every tool call, in order, released or not.
    public var calls: [ToolCall]
    /// The reply's text blocks, joined.
    public var text: String
    public var usage: ClaudeUsage
    /// Calls that were never released: the reply ended at `max_tokens` or was refused right after them.
    public var held: [ToolCall]
}

public enum StreamEvent: Equatable, Sendable {
    /// A tool call that is complete and may run.
    case call(ToolCall)
    case end(TurnEnd)
    /// An `error` event in the stream; `status` is the HTTP status it stands for (529 overloaded, 429, 500).
    case failed(status: Int, kind: String)
}

/// Reads a Messages API event stream, one line at a time (NH-206). Only `data:` lines are read.
///
/// A tool call is released when the next block starts or the reply ends with `tool_use` or `end_turn`, never at its
/// own `content_block_stop`: a block cut off at `max_tokens`, or right before a refusal, also gets a stop event, and
/// its input may be partial. Such a call stays in `held` and never runs.
public struct ConversationStream: Sendable {
    private struct Block: Sendable {
        var type: String
        var text = ""
        var signature = ""
        var id = ""
        var name = ""
        var json = ""
        /// A block type this reader does not know, kept as the stream gave it.
        var other: String?
    }

    private var blocks: [Int: Block] = [:]
    private var done: [(index: Int, block: Block)] = []
    private var held: ToolCall?
    private var stopReason: String?
    private var usage = ClaudeUsage(inputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0)
    private var calls: [ToolCall] = []
    private var ended = false

    public init() {}

    public mutating func feed(_ line: String) -> [StreamEvent] {
        guard !ended, line.hasPrefix("data:") else { return [] }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let event = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any],
              let type = event["type"] as? String else { return [] }
        var out: [StreamEvent] = []
        switch type {
        case "message_start":
            if let u = (event["message"] as? [String: Any])?["usage"] as? [String: Any] { take(u) }
        case "content_block_start":
            out += release()
            guard let index = event["index"] as? Int, let start = event["content_block"] as? [String: Any] else { break }
            blocks[index] = Self.block(start)
        case "content_block_delta":
            guard let index = event["index"] as? Int, let delta = event["delta"] as? [String: Any] else { break }
            blocks[index].map { blocks[index] = Self.apply(delta, to: $0) }
        case "content_block_stop":
            guard let index = event["index"] as? Int, let block = blocks.removeValue(forKey: index) else { break }
            done.append((index, block))
            if block.type == "tool_use" {
                let call = ToolCall(id: block.id, name: block.name, input: block.json.isEmpty ? "{}" : block.json)
                calls.append(call)
                held = call
            }
        case "message_delta":
            if let u = event["usage"] as? [String: Any] { take(u) }
            if let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String {
                stopReason = reason
                if ["tool_use", "end_turn", "stop_sequence"].contains(reason) { out += release() }
            }
        case "message_stop":
            ended = true
            out.append(.end(end()))
        case "error":
            ended = true
            let kind = ((event["error"] as? [String: Any])?["type"] as? String) ?? "error"
            out.append(.failed(status: Self.status(for: kind), kind: String(kind.prefix(40))))
        default: break
        }
        return out
    }

    private mutating func release() -> [StreamEvent] {
        guard let call = held else { return [] }
        held = nil
        return [.call(call)]
    }

    private mutating func take(_ u: [String: Any]) {
        func count(_ key: String, _ old: Int) -> Int { max(old, (u[key] as? NSNumber)?.intValue ?? 0) }
        usage = ClaudeUsage(inputTokens: count("input_tokens", usage.inputTokens),
                            cacheReadTokens: count("cache_read_input_tokens", usage.cacheReadTokens),
                            cacheWriteTokens: count("cache_creation_input_tokens", usage.cacheWriteTokens),
                            outputTokens: count("output_tokens", usage.outputTokens))
    }

    private func end() -> TurnEnd {
        let ordered = done.sorted { $0.index < $1.index }.map(\.block)
        let text = ordered.filter { $0.type == "text" }.map(\.text).joined(separator: " ")
        return TurnEnd(stopReason: stopReason, content: ordered.map(Self.serialized), calls: calls, text: text,
                       usage: usage, held: held.map { [$0] } ?? [])
    }

    private static func block(_ start: [String: Any]) -> Block {
        let type = start["type"] as? String ?? ""
        var b = Block(type: type)
        switch type {
        case "text": b.text = start["text"] as? String ?? ""
        case "thinking":
            b.text = start["thinking"] as? String ?? ""
            b.signature = start["signature"] as? String ?? ""
        case "redacted_thinking": b.text = start["data"] as? String ?? ""
        case "tool_use":
            b.id = start["id"] as? String ?? ""
            b.name = start["name"] as? String ?? ""
        default:
            let data = try? JSONSerialization.data(withJSONObject: start, options: [.sortedKeys])
            b.other = data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }
        return b
    }

    private static func apply(_ delta: [String: Any], to block: Block) -> Block {
        var b = block
        switch delta["type"] as? String {
        case "text_delta": b.text += delta["text"] as? String ?? ""
        case "thinking_delta": b.text += delta["thinking"] as? String ?? ""
        case "signature_delta": b.signature += delta["signature"] as? String ?? ""
        case "input_json_delta": b.json += delta["partial_json"] as? String ?? ""
        default: break
        }
        return b
    }

    /// The block as it goes back in the next request. A tool input that is not a JSON object goes back as `{}`.
    private static func serialized(_ b: Block) -> String {
        if let other = b.other { return other }
        let pairs: [(String, OrderedJSON)]
        switch b.type {
        case "thinking": pairs = [("type", .string("thinking")), ("thinking", .string(b.text)), ("signature", .string(b.signature))]
        case "redacted_thinking": pairs = [("type", .string("redacted_thinking")), ("data", .string(b.text))]
        case "tool_use":
            let call = ToolCall(id: b.id, name: b.name, input: b.json.isEmpty ? "{}" : b.json)
            let head = OrderedJSON.object([("type", .string("tool_use")), ("id", .string(b.id)), ("name", .string(b.name))]).serialized
            return String(head.dropLast()) + ",\"input\":" + (call.inputIsObject ? call.input : "{}") + "}"
        default: pairs = [("type", .string("text")), ("text", .string(b.text))]
        }
        return OrderedJSON.object(pairs).serialized
    }

    static func status(for kind: String) -> Int {
        switch kind {
        case "overloaded_error": 529
        case "rate_limit_error": 429
        case "api_error": 500
        default: 400
        }
    }
}
