import Foundation

/// One recorded screen: what the task's observer would have read.
public struct ReplayScreenFrame: Equatable, Sendable, Codable {
    public struct Element: Equatable, Sendable, Codable {
        public var role: String
        public var title: String
        public var value: String?
        public var states: [String]?
        public init(role: String, title: String, value: String? = nil, states: [String]? = nil) {
            self.role = role; self.title = title; self.value = value; self.states = states
        }
    }
    public var app: String
    public var windowTitle: String
    public var url: String?
    public var elements: [Element]
    public init(app: String, windowTitle: String, url: String? = nil, elements: [Element]) {
        self.app = app; self.windowTitle = windowTitle; self.url = url; self.elements = elements
    }

    /// The frame as an observation, for the success checks (numbers from 1 in order).
    public func observation() -> ScreenObservation {
        ScreenObservation(app: app, windowTitle: windowTitle, url: url, mode: .command,
                          elements: elements.enumerated().map { i, e in
                              ObservedElement(number: i + 1, role: e.role, title: e.title, value: e.value, states: e.states ?? [])
                          })
    }
}

/// A recorded run of one scenario: the model's replies in order (each the JSON object the model returns, kept as text
/// so replay decodes it through `IntentDecoder` like a live reply), optional token counts per reply, the screens in
/// order (screen `k` is what the task sees after reply `k` acted; screen 0 before the first; the last repeats), and the
/// clipboard and scratch files the final check sees.
public struct ReplayScript: Equatable, Sendable {
    public var scenario: String
    public var replies: [String]
    public var usage: [ClaudeUsage]
    public var screens: [ReplayScreenFrame]
    public var clipboard: String?
    public var files: Set<String>

    public init(scenario: String, replies: [String], usage: [ClaudeUsage] = [], screens: [ReplayScreenFrame],
                clipboard: String? = nil, files: Set<String> = []) {
        self.scenario = scenario; self.replies = replies; self.usage = usage; self.screens = screens
        self.clipboard = clipboard; self.files = files
    }

    /// The screen after `replies` replies have acted.
    public func screen(after replies: Int) -> ReplayScreenFrame { screens[min(max(0, replies), screens.count - 1)] }
}

public enum BenchRecording {
    private struct RawUsage: Decodable { var input: Int?; var cacheRead: Int?; var cacheWrite: Int?; var output: Int? }
    private struct Raw: Decodable {
        var scenario: String?
        var replies: [JSONValue]?
        var usage: [RawUsage]?
        var screens: [ReplayScreenFrame]?
        var clipboard: String?
        var files: [String]?
    }
    /// Any JSON value, re-encoded as text so the reply goes through the same decoder a live reply does.
    private struct JSONValue: Decodable {
        let text: String
        init(from d: Decoder) throws {
            let any = try d.singleValueContainer().decode(AnyJSON.self)
            let data = try JSONSerialization.data(withJSONObject: any.value, options: [.sortedKeys, .fragmentsAllowed])
            text = String(decoding: data, as: UTF8.self)
        }
    }
    private struct AnyJSON: Decodable {
        let value: Any
        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()
            if c.decodeNil() { value = NSNull() }
            else if let b = try? c.decode(Bool.self) { value = b }
            else if let n = try? c.decode(Double.self) { value = n }
            else if let s = try? c.decode(String.self) { value = s }
            else if let a = try? c.decode([AnyJSON].self) { value = a.map(\.value) }
            else { value = try c.decode([String: AnyJSON].self).mapValues(\.value) }
        }
    }

    /// Decodes `{"scenarios": [...]}`. Every script needs a scenario name (no repeats), at least one reply and one screen,
    /// and no more usage entries than replies.
    public static func load(_ data: Data) throws -> [ReplayScript] {
        struct File: Decodable { var scenarios: [Raw] }
        let file: File
        do { file = try JSONDecoder().decode(File.self, from: data) }
        catch { throw ScenarioFileError(message: "recording is not valid JSON for {\"scenarios\": [...]}: \(error.localizedDescription)") }
        var seen = Set<String>()
        return try file.scenarios.enumerated().map { i, raw in
            let name = raw.scenario ?? "recording #\(i + 1)"
            func bad(_ why: String) -> ScenarioFileError { ScenarioFileError(message: "\(name): \(why)") }
            guard let n = raw.scenario, !n.isEmpty else { throw bad("missing scenario") }
            guard seen.insert(n).inserted else { throw bad("duplicate scenario") }
            guard let replies = raw.replies, !replies.isEmpty else { throw bad("needs at least one reply") }
            guard let screens = raw.screens, !screens.isEmpty else { throw bad("needs at least one screen") }
            let usage = (raw.usage ?? []).map {
                ClaudeUsage(inputTokens: $0.input ?? 0, cacheReadTokens: $0.cacheRead ?? 0, cacheWriteTokens: $0.cacheWrite ?? 0,
                            outputTokens: $0.output ?? 0)
            }
            guard usage.count <= replies.count else { throw bad("more usage entries than replies") }
            return ReplayScript(scenario: n, replies: replies.map(\.text), usage: usage, screens: screens,
                                clipboard: raw.clipboard, files: Set(raw.files ?? []))
        }
    }
}
