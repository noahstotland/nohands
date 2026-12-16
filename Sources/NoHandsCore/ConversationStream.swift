import Foundation

/// One complete tool call from a streamed reply. `input` is the raw JSON text the model wrote.
public struct ToolCall: Equatable, Sendable {
    public var id: String
    public var name: String
    public var input: String
    /// The client toolset a member call belongs to (`"computer"`, plan V6); nil for a tool the app defined.
    public var toolset: String?
    public init(id: String, name: String, input: String, toolset: String? = nil) {
        self.id = id; self.name = name; self.input = input; self.toolset = toolset
    }

    /// True when `input` parses as a JSON object; anything else is sent back as `{}` and answered as invalid.
    public var inputIsObject: Bool { (try? JSONSerialization.jsonObject(with: Data(input.utf8))) is [String: Any] }
}

/// How a streamed reply ended.
public struct TurnEnd: Equatable, Sendable {
    public var stopReason: String?
    /// The assistant content to send back, in order and unchanged (text, thinking with its signature, redacted
    /// thinking, tool use), each block serialized. Empty text blocks are left out; after a server-side fallback,
    /// so are the thinking and tool-use blocks before the last `fallback` block, which stays where it was.
    public var content: [String]
    /// Every tool call after the last `fallback` block (all of them without one), in order, released or not. Each
    /// gets a `tool_result` in the next turn.
    public var calls: [ToolCall]
    /// Calls from an attempt the API declined mid-stream, released (so they ran) before the `fallback` block. They
    /// are not echoed back, so they get no `tool_result`; the next turn reports them as text.
    public var voided: [ToolCall] = []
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
    /// A `fallback` block: the API declined the attempt so far and another model goes on. Calls released before it
    /// are not in the history (`TurnEnd.voided`); what they decided (a `done`, a question, held acts) no longer stands.
    case switched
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
        var toolset: String?
        /// A block type this reader does not know, kept as the stream gave it.
        var other: String?
    }

    private var blocks: [Int: Block] = [:]
    private var done: [(index: Int, block: Block)] = []
    private var held: ToolCall?
    private var stopReason: String?
    private var usage = ClaudeUsage(inputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0)
    private var calls: [(index: Int, call: ToolCall)] = []
    private var released: Set<String> = []
    /// The index of the last `fallback` block: the API declined the attempt before it and another model went on.
    private var boundary = -1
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
            let message = event["message"] as? [String: Any]
            usage.model = message?["model"] as? String ?? usage.model
            if let u = message?["usage"] as? [String: Any] { take(u) }
        case "content_block_start":
            guard let index = event["index"] as? Int, let start = event["content_block"] as? [String: Any] else { break }
            if start["type"] as? String == "fallback" {
                // The declined attempt's last call may be cut short: it never runs.
                held = nil
                boundary = index
                out.append(.switched)
            } else {
                out += release()
            }
            blocks[index] = Self.block(start)
        case "content_block_delta":
            guard let index = event["index"] as? Int, let delta = event["delta"] as? [String: Any] else { break }
            blocks[index].map { blocks[index] = Self.apply(delta, to: $0) }
        case "content_block_stop":
            guard let index = event["index"] as? Int, let block = blocks.removeValue(forKey: index) else { break }
            done.append((index, block))
            if block.type == "tool_use" {
                let call = ToolCall(id: block.id, name: block.name, input: block.json.isEmpty ? "{}" : block.json,
                                    toolset: block.toolset)
                calls.append((index, call))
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
        released.insert(call.id)
        return [.call(call)]
    }

    private mutating func take(_ u: [String: Any]) {
        func count(_ key: String, _ old: Int) -> Int { max(old, (u[key] as? NSNumber)?.intValue ?? 0) }
        usage = ClaudeUsage(inputTokens: count("input_tokens", usage.inputTokens),
                            cacheReadTokens: count("cache_read_input_tokens", usage.cacheReadTokens),
                            cacheWriteTokens: count("cache_creation_input_tokens", usage.cacheWriteTokens),
                            outputTokens: count("output_tokens", usage.outputTokens), model: usage.model,
                            fast: usage.fast || u["speed"] as? String == "fast")
    }

    private func end() -> TurnEnd {
        let ordered = done.sorted { $0.index < $1.index }
        let kept = ordered.filter { item in
            let b = item.block
            if b.type == "text" { return !b.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return item.index >= boundary || b.type == "fallback"
        }.map(\.block)
        let text = kept.filter { $0.type == "text" }.map(\.text).joined(separator: " ")
        let after = calls.filter { $0.index > boundary }.map(\.call)
        let voided = calls.filter { $0.index < boundary && released.contains($0.call.id) }.map(\.call)
        return TurnEnd(stopReason: stopReason, content: kept.map(Self.serialized), calls: after, voided: voided, text: text,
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
            b.toolset = start["toolset_name"] as? String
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
            // A toolset member's block goes back with its `toolset_name` (plan V6); a defined tool's is unchanged.
            let head = OrderedJSON.object([("type", .string("tool_use")), ("id", .string(b.id)), ("name", .string(b.name))]
                                          + (b.toolset.map { [("toolset_name", .string($0))] } ?? [])).serialized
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
        case "invalid_request_error": 400
        case "request_too_large": 413
        case "authentication_error": 401
        case "permission_error": 403
        case "not_found_error": 404
        default: 500
        }
    }
}

/// Splits a server-sent event byte stream into lines at LF only, dropping a CR before it (NH-206). Unicode line
/// separators inside an event's JSON stay in the line.
public struct EventLines: Sendable {
    private var buffer: [UInt8] = []
    public init() {}

    public mutating func push(_ byte: UInt8) -> String? {
        guard byte == 0x0A else { buffer.append(byte); return nil }
        return flush() ?? ""
    }

    /// The bytes since the last line end, as a line; nil when there are none.
    public mutating func flush() -> String? {
        guard !buffer.isEmpty else { return nil }
        if buffer.last == 0x0D { buffer.removeLast() }
        defer { buffer.removeAll(keepingCapacity: true) }
        return String(decoding: buffer, as: UTF8.self)
    }
}
