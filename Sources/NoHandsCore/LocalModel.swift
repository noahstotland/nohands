import Foundation

public enum LocalModelStatus: Equatable, Sendable {
    case notRunning, modelMissing, downloading(Double?), downloadFailed, ready
}

public enum PullEvent: Equatable, Sendable {
    case progress(Double?), success, error(String)

    /// Parses one NDJSON line of Ollama's `/api/pull` stream; nil for blank or undecodable lines.
    public static func parse(line: String) -> PullEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let o = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any] else { return nil }
        if let e = o["error"] as? String { return .error(e) }
        if o["status"] as? String == "success" { return .success }
        if let total = (o["total"] as? NSNumber)?.doubleValue, total > 0,
           let done = (o["completed"] as? NSNumber)?.doubleValue {
            return .progress(min(max(done / total, 0), 1))
        }
        return .progress(nil)
    }
}

public enum LocalModelMenu {
    public static func text(_ s: LocalModelStatus, model: String, ollamaInstalled: Bool) -> String {
        switch s {
        case .notRunning: return ollamaInstalled ? "Start Ollama" : "Install Ollama…"
        case .modelMissing: return "Download local model (≈ \(approxDownloadGB(model: model)) GB)"
        case .downloading(let p):
            if let p { return "Downloading local model… \(Int((p * 100).rounded()))%" }
            return "Downloading local model…"
        case .downloadFailed: return "Download failed: retry"
        case .ready: return "Local model: ready (\(model))"
        }
    }

    /// The one line that offers a better default to a Mac still on an earlier one.
    public static func offerText(_ model: String) -> String {
        "Download the better local model (≈ \(approxDownloadGB(model: model)) GB)"
    }

    public static func actionable(_ s: LocalModelStatus) -> Bool {
        switch s {
        case .notRunning, .modelMissing, .downloadFailed: return true
        case .downloading, .ready: return false
        }
    }

    public static func approxDownloadGB(model: String) -> String {
        switch model {
        case "qwen2.5:7b-instruct": return "4.7"
        case "qwen2.5:3b-instruct": return "1.9"
        case "qwen3.5:9b": return "7.6"
        case "qwen3.5:9b-q4_K_M": return "6.6"
        default: return "?"
        }
    }
}

/// Which Ollama model the local backend uses, given what is installed. A Mac that already has an earlier default keeps
/// using it until the user downloads the new one: the switch is offered, never forced.
public enum LocalModelChoice {
    /// Defaults NoHands set before the current ones, best first.
    public static let earlierDefaults = ["qwen2.5:7b-instruct"]

    /// `configured` is `localModel` from config.json (nil when unset); `installed` holds Ollama's tag names.
    /// `offer` is the recommended model to download, when an earlier default stands in for it.
    public static func resolve(configured: String?, recommended: String, installed: Set<String>) -> (model: String, offer: String?) {
        if let configured { return (configured, nil) }
        if isInstalled(recommended, in: installed) { return (recommended, nil) }
        if let earlier = earlierDefaults.first(where: { $0 != recommended && isInstalled($0, in: installed) }) { return (earlier, recommended) }
        return (recommended, nil)
    }

    /// Ollama lists an untagged model as `name:latest`.
    public static func isInstalled(_ model: String, in installed: Set<String>) -> Bool {
        installed.contains(model.contains(":") ? model : model + ":latest")
    }
}

public enum WarmPolicy {
    public static let interval: Duration = .seconds(1200)

    public static func shouldWarm(now: ContinuousClock.Instant, last: ContinuousClock.Instant?,
                                  listening: Bool, status: LocalModelStatus) -> Bool {
        guard listening, status == .ready else { return false }
        guard let last else { return true }
        return last.duration(to: now) >= interval
    }
}

/// Logic behind the Model submenu's "Local model" list (NH-405): the models the local server has, as menu rows.
public enum LocalModelPicker {
    public struct Row: Equatable, Sendable {
        /// What choosing the row writes to `localModel`; nil for a row that only informs.
        public let model: String?
        public let title: String
        public let checked: Bool
    }

    /// The models NoHands was measured on: the RAM defaults (`AppConfig.defaultLocalModel`) and the earlier default.
    public static let tested = ["qwen3.5:9b", "qwen3.5:9b-q4_K_M", "qwen2.5:3b-instruct"] + LocalModelChoice.earlierDefaults

    /// `names` is what the server lists (nil when it is not running). Tested models first in `tested` order, the rest
    /// by name and marked untested; embedding models are left out; `current` is checked (`api.lists` matching).
    public static func rows(names: Set<String>?, current: String, api: LocalAPI) -> [Row] {
        guard let names else { return [Row(model: nil, title: "Local server not running", checked: false)] }
        let chat = names.filter { !$0.lowercased().contains("embed") }
        let known = tested.filter(chat.contains)
        let others = chat.subtracting(known).sorted()
        let rows = (known + others).map { name in
            Row(model: name, title: known.contains(name) ? name : name + " (untested)", checked: api.lists(current, in: [name]))
        }
        return rows.isEmpty ? [Row(model: nil, title: "No models on the local server", checked: false)] : rows
    }

    /// `existing` (nil means no file, treated as `{}`) with `localModel` set to `model` and nothing else changed.
    public static func merged(existing: Data?, model: String) throws -> Data {
        try ConfigPatch.merged(existing: existing, key: "localModel", value: model)
    }
}
