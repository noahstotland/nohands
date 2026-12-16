import Foundation

/// The `localAPI` config key (NH-389): the API the loopback model server at `ollamaURL` speaks. `ollama` is Ollama's
/// own (`/api/chat`, NDJSON streams, `/api/tags`); `openai` is the OpenAI-compatible one LM Studio, llama.cpp's server,
/// vLLM and Ollama's `/v1` serve (`/v1/chat/completions`, server-sent events, `/v1/models`). `ModelPrompt` builds the
/// request and reads the answer for either; the Ollama-only paths (download, warm-up, the classic loop, pack making)
/// are skipped in `openai`.
public enum LocalAPI: String, Codable, Sendable, CaseIterable {
    case ollama, openai

    /// Appended to `ollamaBaseURL`, which keeps the loopback and `http` check in both modes.
    public var chatPath: String { self == .ollama ? "api/chat" : "v1/chat/completions" }
    public var modelsPath: String { self == .ollama ? "api/tags" : "v1/models" }

    /// The model names a status reply lists: Ollama's `models[].name`, OpenAI's `data[].id`.
    public func modelNames(from data: Data) -> Set<String> {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let list = root?[self == .ollama ? "models" : "data"] as? [[String: Any]] ?? []
        return Set(list.compactMap { $0[self == .ollama ? "name" : "id"] as? String })
    }

    /// Whether the server lists `model`. Ollama lists an untagged model as `name:latest`; an OpenAI server's ids are
    /// matched as they are.
    public func lists(_ model: String, in names: Set<String>) -> Bool {
        self == .ollama ? LocalModelChoice.isInstalled(model, in: names) : names.contains(model)
    }

    /// One line of a streamed answer: the text it adds, whether the answer is complete, or the server's error.
    public struct StreamPiece: Equatable, Sendable {
        public var text = ""
        public var done = false
        public var error: String?
    }

    /// Reads one streamed line: an NDJSON object from Ollama, a server-sent event (`data: {…}`, `data: [DONE]`)
    /// otherwise. Nil for a line that carries nothing: blank, a comment (`: …`), another event field, or not JSON.
    public func streamPiece(_ line: String) -> StreamPiece? {
        var json = line.trimmingCharacters(in: .whitespaces)
        if self == .openai {
            guard json.hasPrefix("data:") else { return nil }
            json = json.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if json == "[DONE]" { return StreamPiece(done: true) }
        }
        guard !json.isEmpty, let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return nil }
        if let error = object["error"] as? String { return StreamPiece(error: error) }
        if let error = (object["error"] as? [String: Any])?["message"] as? String { return StreamPiece(error: error) }
        if self == .ollama {
            return StreamPiece(text: (object["message"] as? [String: Any])?["content"] as? String ?? "",
                               done: object["done"] as? Bool == true)
        }
        let delta = ((object["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any])?["content"] as? String
        return StreamPiece(text: delta ?? "")
    }
}
