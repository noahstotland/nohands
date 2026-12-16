import Foundation
import NoHandsCore

/// Pure text helpers for the voice pipeline (HUD messages and the per-utterance log summary).
public enum PipelineText {
    public static let didntCatch = "didn't catch that"
    public static let localNotRunning = "local model not running: start Ollama"
    public static let localNotDownloaded = "local model not downloaded: see the NoHands menu"
    public static let needsOllama = "this needs Ollama: set localAPI to ollama"
    public static let llmDisabled = "LLM off (intentBackend is off)"
    public static let llmOff = "LLM off: choose Set Claude API key… in the menu"
    public static let stopped = "stopped"
    public static let skippedBusy = "skipped (busy)"
    /// A held utterance discarded by a stop, or one that waited longer than the held-job limit.
    public static let dropped = "dropped"
    public static let cancelled = "cancelled"
    public static let stopping = "stopping the task"
    public static let noPick = "no pick: say it again"
    public static let rewriting = "rewriting…"
    public static let notConfirmed = "not confirmed"
    /// The row while the local router decides (L2).
    public static let routing = "thinking…"
    public static let working = "working…"
    /// A short task (L8) reads the front app's menus and controls before the model chooses.
    public static let shortTaskLooking = "looking at the menus…"
    /// The answer step's model call (plan C6).
    public static let answering = "answering…"
    public static let answerFailed = "couldn't answer that: ask again"
    /// The answer panel closed on the user's words.
    public static let answerClosed = "closed"
    public static let noYes = "no yes in 30 s"
    /// The row while a fixed phrase waits for its spoken yes.
    public static func sayYes(to phrase: String) -> String { "say yes to \(phrase)" }
    /// A dry run's row (NH-393): what the words would do; nothing ran.
    public static func would(_ what: String) -> String { "would: \(what)" }
    public static let dryRunEmpty = "dry run: say a command after it"

    /// A dry run of the router's choice; nil for a choice that runs nothing anyway (a line, nothing) or hands off.
    public static func would(_ step: RouterStep) -> String? {
        func skill(_ name: String) -> String {
            SkillCatalog.named(name)?.about.split(separator: ",").first.map(String.init) ?? name
        }
        switch step {
        case .runSkill(let call): return would(skill(call.name))
        case .runCommand(let phrase): return would(phrase)
        case .write(_, _, let call): return would(call.map { "write it, then " + skill($0.name) } ?? "write it into the field")
        case .runChain(let chain): return would(chain.steps.map { skill($0.skill) }.joined(separator: ", then "))
        case .notSupported, .planChain, .tell, .nothing: return nil
        }
    }

    /// The finish HUD for a task.
    public static func hud(for outcome: TaskOutcome) -> String {
        switch outcome {
        case .done(let intent): intent.isEmpty ? "done" : "done · \(intent)"
        case .stuck(let reason): "stuck: \(reason)"
        case .ignored: didntCatch
        case .stopped: stopped
        case .failed(let message): message
        }
    }

    /// HUD text for a failed intent resolution; nil means show nothing (the request was cancelled).
    public static func hud(for error: IntentError) -> String? {
        switch error {
        case .cancelled: nil
        case .noAPIKey: llmOff
        case .network: "no network"
        case .timeout: "timed out"
        case .http(let code, _): "LLM error (\(code))"
        case .decode: didntCatch
        case .localUnavailable: localNotRunning
        case .modelMissing: localNotDownloaded
        case .needsOllama: needsOllama
        }
    }

    /// Short description of a routing decision for the one-line log.
    /// `detailed: false` (the default) is payload-free and safe for public logs; `true` includes payloads
    /// (typed text, element and app names) and belongs only in private log fields or a terminal.
    /// A memory phrase when the app runs without a memory store.
    public static let memoryOff = "memory isn't available here"

    public static func summary(_ routing: Routing, detailed: Bool = false) -> String {
        switch routing {
        case .execute(let actions): "execute \(detailed ? describe(actions) : ActionSummary.kinds(actions))"
        case .resolveWithLLM: "llm"
        case .ignore(let reason): "ignore(\(reason))"
        case .reject(let message): detailed ? "reject(\(message))" : "reject"
        case .macro(let macro): detailed ? "macro(\(macro.name), \(macro.steps.count) steps)" : "macro"
        case .forgetRoutes(let all): all ? "forget all routes" : "forget that route"
        case .memory: "memory"
        case .confirm(let held): detailed ? "confirm(\(held.phrase))" : "confirm"
        }
    }

    public static func describe(_ actions: [Action]) -> String {
        // A file request is logged by its kind, never by the words or a hit's name.
        let text = actions.map { action -> String in
            if case .openFile(let request) = action { return request.logName }
            return String(describing: action)
        }.joined(separator: ", ")
        return "[\(text.count > 160 ? String(text.prefix(160)) + "…" : text)]"
    }

    /// The one-line latency record: `[asr=…ms total=…ms] <transcript> -> <summary>`.
    public static func logLine(trace: LatencyTrace, transcript: String, summary: String) -> String {
        "[\(trace.summary)] \(transcript) -> \(summary)"
    }

    /// Truncates for the menu: at most `limit` characters, with an ellipsis when cut.
    public static func truncated(_ text: String, limit: Int = 60) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }
}
