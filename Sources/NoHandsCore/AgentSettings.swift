import Foundation

/// The Claude agent harness's model and budget (plan A3), checked: a known model, an effort in `AppConfig.efforts`,
/// fast mode only on a model that has it, steps and the token cap in range. Read through `AppConfig.agentSettings`.
/// The classic conversation loop does not read these; it keeps `intentModel`, `intentEffort` and `maxTaskSteps`.
public struct AgentSettings: Equatable, Sendable {
    public var model: String
    /// Always sent as `output_config.effort`: the API's default differs by model (`medium` on Claude Opus 5.5).
    public var effort: String
    /// On only for a model with fast mode; `resolve` drops it otherwise, so it is never sent and refused.
    public var fastMode: Bool
    public var maxSteps: Int
    /// The task's spend cap in input-equivalent tokens (`ClaudeModels.weightedTokens`).
    public var taskTokenCap: Int
    /// Offer the computer-use toolset (plan V6): pixel clicks, drags and `zoom` where the element list is poor.
    public var pixelTools: Bool

    public static let defaultModel = ClaudeModels.agentDefault
    public static let defaultEffort = "low"
    public static let defaultMaxSteps = 40
    public static let stepRange = 1...100
    /// Provisional until M1 measures a real task: a 40-step task on Claude Opus 5.5 at `low` is about 489,000
    /// (docs/configuration.md shows the arithmetic), about $2.00 at $4 per million.
    public static let defaultTaskTokenCap = 500_000
    public static let capRange = 20_000...20_000_000

    public init(model: String = AgentSettings.defaultModel, effort: String = AgentSettings.defaultEffort, fastMode: Bool = false,
                maxSteps: Int = AgentSettings.defaultMaxSteps, taskTokenCap: Int = AgentSettings.defaultTaskTokenCap,
                pixelTools: Bool = true) {
        self.model = model; self.effort = effort; self.fastMode = fastMode; self.maxSteps = maxSteps; self.taskTokenCap = taskTokenCap
        self.pixelTools = pixelTools
    }

    /// `"fast"` when fast mode is on, else nil (the field is left out).
    public var speed: String? { fastMode ? "fast" : nil }

    /// A fresh spend count for one task under this cap.
    public var taskSpend: TaskSpend { TaskSpend(cap: taskTokenCap, model: model, fast: fastMode) }

    /// The configured values, checked. Each value that is not taken falls back and adds one line saying so.
    public static func resolve(model: String, effort: String, fastMode: Bool, maxSteps: Int, taskTokenCap: Int)
        -> (settings: AgentSettings, notes: [String]) {
        var s = AgentSettings(), notes: [String] = []
        if ClaudeModels.info(model) != nil { s.model = model }
        else { notes.append("agentModel \"\(model.prefix(60))\" is not a model NoHands knows; using \(defaultModel)") }
        if AppConfig.efforts.contains(effort) { s.effort = effort }
        else { notes.append("agentEffort \"\(effort.prefix(20))\" is not low, medium, high, xhigh or max; using \(defaultEffort)") }
        if fastMode {
            if ClaudeModels.info(s.model)?.hasFastMode == true { s.fastMode = true }
            else { notes.append("agentFastMode is off: \(s.model) has no fast mode") }
        }
        s.maxSteps = min(max(maxSteps, stepRange.lowerBound), stepRange.upperBound)
        if taskTokenCap <= 0 {
            notes.append("agentTaskTokenCap must be above 0; using \(defaultTaskTokenCap)")
        } else {
            s.taskTokenCap = min(max(taskTokenCap, capRange.lowerBound), capRange.upperBound)
        }
        return (s, notes)
    }
}

/// One task's running spend against its cap (plan A3). Each finished request adds its usage, weighed by price
/// (`ClaudeModels.weightedTokens`): a cache read counts what it costs, not as a full token. The loop checks `reached`
/// before it sends the next request; a request in flight is never cut.
public struct TaskSpend: Equatable, Sendable {
    public let cap: Int
    public let model: String
    public let fast: Bool
    public private(set) var tokens: Double = 0

    public init(cap: Int, model: String, fast: Bool) { self.cap = cap; self.model = model; self.fast = fast }

    public mutating func add(_ usage: ClaudeUsage?) {
        guard let usage else { return }
        tokens += ClaudeModels.weightedTokens(usage, model: model, fast: fast)
    }

    public var reached: Bool { tokens >= Double(cap) }

    /// The one line a task ends with at the cap: what was reached and how to raise it.
    public var stopLine: String {
        "stopped at this task's token cap (\(ClaudeUsageTotal.short(cap))): raise agentTaskTokenCap in config.json"
    }
}
