import Foundation

/// One router request (plan L2): the words, the app in front and the grammar commands offered, made into the one
/// constrained call (`RouterPrompt`) and decoded back (`RouterResult.decode`).
public struct RouterRequest: Sendable, Equatable {
    /// The most near commands one request offers: enough for a misheard command's rivals, few enough to keep the
    /// request short.
    public static let maxCandidates = 5

    public var say: String
    public var app: String
    public var candidates: [String]
    /// The front app's note from its pack (plan S8), as a pack holds it; nil when it has none.
    public var note: String?
    /// The recognizer's words it was unsure of (plan P2), as `UnsureWord.line` writes them; nil when none.
    public var unsure: String?

    public init(say: String, app: String, candidates: [String], note: String? = nil, unsure: String? = nil) {
        self.say = say; self.app = app; self.candidates = Array(candidates.prefix(Self.maxCandidates)); self.note = note
        self.unsure = unsure
    }

    /// The candidates from `grammar` for `say` with the app whose bundle ID is `frontmost` in front, and that app's note.
    public init(say: String, app: String, grammar: CommandGrammar, frontmost: String?) {
        self.init(say: say, app: app, candidates: grammar.routerCandidates(say, frontmost: frontmost),
                  note: grammar.packs.note(for: frontmost))
    }

    public var prompt: ModelPrompt { RouterPrompt.prompt(say: say, app: app, candidates: candidates, note: note, unsure: unsure) }

    /// The second call for a request the router said is a chain (`RouterResult.plansChain`).
    public var planPrompt: ModelPrompt { ChainPrompt.prompt(say: say, app: app) }

    /// The planner's JSON text as a checked result: a chain, a refused chain or `not_supported`, never another plan.
    public func decodePlan(_ payload: String, catalog: [SkillDefinition] = SkillCatalog.all) throws(ModelAnswerError) -> RouterResult {
        try RouterRequest.plan(try ModelPrompt.object(payload), catalog: catalog)
    }

    static func plan(_ o: [String: Any], catalog: [SkillDefinition]) throws(ModelAnswerError) -> RouterResult {
        switch try RouterResult.decode(o, candidates: [], catalog: catalog) {
        case .chain(let c): return .chain(c)
        case .refusedChain(let r): return .refusedChain(r)
        case .notSupported(let r): return .notSupported(reason: r)
        default: return .refusedChain(ChainRejection.notSteps.reason)
        }
    }

    /// The model's JSON text as a checked result.
    public func decode(_ payload: String, catalog: [SkillDefinition] = SkillCatalog.all) throws(ModelAnswerError) -> RouterResult {
        try RouterResult.decode(try ModelPrompt.object(payload), candidates: candidates, catalog: catalog)
    }
}

/// What the pipeline does with one router answer (L2). Pure, so the mapping is tested without a model.
public enum RouterStep: Equatable, Sendable {
    /// Run through `SkillRunner.run`, behind `SkillGuard`.
    case runSkill(SkillCall)
    /// Run the grammar command as if it had been heard right, its guards and asking first included.
    case runCommand(String)
    /// Text the writer (L3) must compose: a `write_only` answer, or a skill whose `wording` is `reported`. `call` is
    /// the skill to run with the written text in `body`, nil for text to put in the field in front.
    case write(body: String, wording: String, call: SkillCall?)
    /// Two or three skills in order (L4), run by the chain's flow: each step through `SkillRunner.run`.
    case runChain(SkillChain)
    /// The router said the request is a chain: make the second call (`RouterRequest.planPrompt`), then map its answer.
    case planChain
    /// One line on the prompt's row and nothing run.
    case tell(String)
    /// Nothing at all: speech not meant for the computer.
    case nothing

    /// No skill or offered command fits: the line names what would make it work. L6 hands such a request to Claude
    /// when a key is set.
    public static let notSupportedLine = "can't do that on the local model: a Claude key can"
    /// A required field the request did not say.
    public static func missingLine(_ field: String) -> String {
        field == "recipient" ? "say who it's for" : "say the \(field) too"
    }

    /// A chain the code refused: nothing of it ran.
    public static func refusedLine(_ reason: String) -> String { "can't chain that: \(reason)" }

    public static func from(_ result: RouterResult, catalog: [SkillDefinition] = SkillCatalog.all) -> RouterStep {
        switch result {
        case .refusedChain(let reason): return .tell(refusedLine(reason))
        case .plansChain: return .planChain
        case .chain(let chain):
            if let gap = chain.missing(catalog: catalog) { return .tell(missingLine(gap.field)) }
            return .runChain(chain)
        case .ignore: return .nothing
        case .notSupported: return .tell(notSupportedLine)
        case .command(let phrase): return .runCommand(phrase)
        case .writeOnly(let body, let wording): return .write(body: body, wording: wording, call: nil)
        case .skill(let call):
            do throws(SkillRejection) {
                _ = try call.checked(catalog: catalog)
            } catch {
                if case .missingField(_, let field) = error { return .tell(missingLine(field)) }
                return .tell(error.reason)
            }
            if call.text("wording") == "reported" {
                return .write(body: call.text("body") ?? "", wording: "reported", call: call)
            }
            return .runSkill(call)
        }
    }
}
