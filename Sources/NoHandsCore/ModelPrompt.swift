import Foundation

/// One JSON-answer model call, independent of the backend: a fixed system prompt and example turns (the cached
/// prefix), the request's own user message last, and the schema the answer must follow. The router, the writer and the
/// rubric are each one of these; `ollamaBody` and `claudeBody` turn it into either backend's request.
public struct ModelPrompt: Sendable, Equatable {
    public var system: String
    public var examples: [(user: String, assistant: String)]
    public var user: String
    public var schema: OrderedJSON
    public var maxTokens: Int

    public init(system: String, examples: [(user: String, assistant: String)] = [], user: String, schema: OrderedJSON,
                maxTokens: Int = 1024) {
        self.system = system; self.examples = examples; self.user = user; self.schema = schema; self.maxTokens = maxTokens
    }

    public static func == (a: ModelPrompt, b: ModelPrompt) -> Bool {
        a.system == b.system && a.user == b.user && a.schema == b.schema && a.maxTokens == b.maxTokens
            && a.examples.map(\.user) == b.examples.map(\.user) && a.examples.map(\.assistant) == b.examples.map(\.assistant)
    }

    private static func message(_ role: String, _ content: String) -> OrderedJSON {
        .object([("role", .string(role)), ("content", .string(content))])
    }

    /// `num_ctx` and `keep_alive` equal a task step's, so a router call after a task step does not reload the model.
    /// `think` is off by default (see `OllamaThink`); nil leaves the field out, so a thinking model reasons first.
    /// `stream` asks for the answer as it is generated, one JSON line per piece (the writer, L3).
    public func ollamaBody(model: String, think: OllamaThink? = .off, stream: Bool = false) -> Data {
        var messages = [Self.message("system", system)]
        for e in examples { messages += [Self.message("user", e.user), Self.message("assistant", e.assistant)] }
        messages.append(Self.message("user", user))
        var fields: [(String, OrderedJSON)] = [
            ("model", .string(model)),
            ("stream", .bool(stream)),
            ("format", schema),
            ("options", OllamaRequestBuilder.options()),
            ("keep_alive", .string(OllamaRequestBuilder.ollamaKeepAlive)),
        ]
        if let think { fields.append(("think", think.json)) }
        fields.append(("messages", .array(messages)))
        return OrderedJSON.object(fields).data
    }

    /// The same call as an OpenAI `/v1/chat/completions` body (NH-389): the schema goes in `response_format` (key order
    /// kept), `think` off is `reasoning_effort` `none` (Ollama's `/v1` reads it as thinking off), `on` or nil sends none.
    /// `num_ctx`, `num_batch` and `keep_alive` have no OpenAI equivalent and are left out; so is `max_tokens`, which the
    /// Ollama body has no cap for either (`maxTokens` is Claude's).
    public func openAIBody(model: String, think: OllamaThink? = .off, stream: Bool = false) -> Data {
        var messages = [Self.message("system", system)]
        for e in examples { messages += [Self.message("user", e.user), Self.message("assistant", e.assistant)] }
        messages.append(Self.message("user", user))
        let format: OrderedJSON = schema == .string("json") ? .object([("type", .string("json_object"))])
            : .object([("type", .string("json_schema")), ("json_schema", .object([
                ("name", .string("answer")), ("schema", schema), ("strict", .bool(true)),
            ]))])
        var fields: [(String, OrderedJSON)] = [
            ("model", .string(model)),
            ("stream", .bool(stream)),
            ("temperature", .int(0)),
            ("response_format", format),
        ]
        if let think, think != .on { fields.append(("reasoning_effort", .string(think == .off ? "none" : think.rawValue))) }
        fields.append(("messages", .array(messages)))
        return OrderedJSON.object(fields).data
    }

    /// The body for the local server's API (`AppConfig.localAPI`).
    public func localBody(_ api: LocalAPI, model: String, think: OllamaThink? = .off, stream: Bool = false) -> Data {
        api == .ollama ? ollamaBody(model: model, think: think, stream: stream) : openAIBody(model: model, think: think, stream: stream)
    }

    /// The system prompt is cached; examples follow as earlier turns so the prefix stays the same between requests.
    public func claudeBody(model: String, effort: String) -> Data {
        func turn(_ role: String, _ text: String) -> OrderedJSON {
            .object([("role", .string(role)), ("content", .array([.object([("type", .string("text")), ("text", .string(text))])]))])
        }
        var messages: [OrderedJSON] = []
        for e in examples { messages += [turn("user", e.user), turn("assistant", e.assistant)] }
        messages.append(turn("user", user))
        return OrderedJSON.object([
            ("model", .string(model)),
            ("max_tokens", .int(maxTokens)),
            ("system", .array([.object([
                ("type", .string("text")), ("text", .string(system)),
                ("cache_control", .object([("type", .string("ephemeral"))])),
            ])])),
            ("output_config", .object([
                ("effort", .string(effort)),
                ("format", .object([("type", .string("json_schema")), ("schema", schema)])),
            ])),
            ("messages", .array(messages)),
        ]).data
    }

    /// The JSON text the model answered with, from an Ollama `/api/chat` response.
    public static func payload(fromOllama data: Data) throws(ModelAnswerError) -> String {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let message = root["message"] as? [String: Any], let content = message["content"] as? String else { throw .noAnswer }
        return content
    }

    /// The JSON text the model answered with, from an OpenAI `/v1/chat/completions` response: `choices[0].message.content`.
    public static func payload(fromOpenAI data: Data) throws(ModelAnswerError) -> String {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let message = (root["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any],
              let content = message["content"] as? String else { throw .noAnswer }
        return content
    }

    /// The answer from the local server's API.
    public static func payload(from api: LocalAPI, _ data: Data) throws(ModelAnswerError) -> String {
        api == .ollama ? try payload(fromOllama: data) : try payload(fromOpenAI: data)
    }

    /// The JSON text the model answered with, from a Claude Messages response. A refusal is no answer.
    public static func payload(fromClaude data: Data) throws(ModelAnswerError) -> String {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw .noAnswer }
        if root["stop_reason"] as? String == "refusal" { throw .refused }
        guard let blocks = root["content"] as? [[String: Any]],
              let text = blocks.first(where: { $0["type"] as? String == "text" })?["text"] as? String else { throw .noAnswer }
        return text
    }

    /// The payload as a JSON object.
    public static func object(_ payload: String) throws(ModelAnswerError) -> [String: Any] {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { throw .notJSON }
        return o
    }
}

public enum ModelAnswerError: Error, Equatable, Sendable {
    case noAnswer, refused, notJSON
    /// The answer is JSON but breaks the result's rules (unknown skill, a field the skill does not have, …).
    case invalid(String)
}

/// Text put into a prompt as data, inside `<tag>…</tag>`: an opening or closing tag of the same name inside it is
/// escaped so it cannot close the block.
public enum PromptData {
    public static func wrap(_ text: String, tag: String) -> String {
        "<\(tag)>\n\(escape(text, tag: tag))\n</\(tag)>"
    }

    public static func escape(_ text: String, tag: String) -> String {
        text.replacingOccurrences(of: #"<[\s\p{Cf}]*(/?)[\s\p{Cf}]*"# + NSRegularExpression.escapedPattern(for: tag),
                                  with: "&lt;$1\(tag)", options: [.regularExpression, .caseInsensitive])
    }
}

/// Ollama's `think` field. Every request NoHands sends carries `off`: a model without thinking accepts and ignores it,
/// and it stops a Qwen3 or Qwen3.5 model reasoning before its JSON, which costs seconds and can break the JSON (L1); `on` is refused by a model without thinking; gpt-oss cannot stop reasoning
/// (it runs `off` as `low`).
public enum OllamaThink: String, Sendable, CaseIterable {
    case off, on, low, medium, high

    var json: OrderedJSON {
        switch self {
        case .off: .bool(false)
        case .on: .bool(true)
        case .low, .medium, .high: .string(rawValue)
        }
    }
}
