import Foundation
import NoHandsCore

/// Runs a chain (plan L4): its steps in order, each through `SkillRunner.run` (the one entry point, behind the guard,
/// the grants and the bench gate). Code puts each result into the later fields by kind (`SkillChain.bind`); short
/// fields a result must fill go through one fill call that sees the result only as `promptBlock`; a step that sends or
/// composes goes through `WriterFlow`, so a recipient resolves as any send's does and a `sends` step shows its draft.
/// A step that fails, is refused or withheld stops the chain with its line; a choice is asked by voice and the chain
/// goes on with the pick. It runs in the task slot: a spoken stop cancels it at any step.
@MainActor public final class ChainFlow {
    public static func stepLine(_ n: Int, of total: Int, _ detail: String) -> String { "step \(n) of \(total) · \(detail)" }
    public static let fillFailedLine = "couldn't read what to fill in: say it again"
    public static let noAnswerLine = "no answer: say it again"
    static let maxQuestions = 2

    let skills: SkillRunner
    let card: any DraftWriting
    /// The router's model, for the fill call; nil when none is set up.
    let filler: (any PromptRunning)?
    let writer: () -> WriterFlow
    let ask: @MainActor (String) async -> String?
    let memory: (any MemoryKeeping)?
    public var onProgress: @MainActor (String) -> Void = { _ in }
    /// The calls run, in order, after binding: for the dry run and tests.
    public private(set) var ran: [SkillCall] = []

    /// `writer` makes the writer's flow for a step that sends or composes (it shares `skills`, `card` and `ask`).
    public init(skills: SkillRunner, card: any DraftWriting, filler: (any PromptRunning)?, memory: (any MemoryKeeping)? = nil,
                writer: @escaping () -> WriterFlow, ask: @escaping @MainActor (String) async -> String?) {
        self.skills = skills; self.card = card; self.filler = filler; self.memory = memory; self.writer = writer; self.ask = ask
    }

    public func run(_ chain: SkillChain, request: String) async -> WriterFlow.Outcome {
        ran = []
        var results: [SkillResult] = []
        var last = ""
        let total = chain.steps.count
        for index in chain.steps.indices {
            if Task.isCancelled { return .stopped }
            var call: SkillCall, fill: ChainFill?, compose: [SkillTurn]?
            switch chain.bind(index, results: results, request: request) {
            case .stop(let line): return .failed(line)
            case .ready(let c, let f, let t): call = c; fill = f; compose = t
            }
            if let fill {
                onProgress(Self.stepLine(index + 1, of: total, "reading what to fill in…"))
                guard let filler else { return .failed(WriterFlow.needsModelLine) }
                let payload: String
                do { payload = try await filler.run(fill.prompt) } catch {
                    if Task.isCancelled { return .stopped }
                    return .failed((error as? IntentError).flatMap(PipelineText.hud(for:)) ?? Self.fillFailedLine)
                }
                if Task.isCancelled { return .stopped }
                guard let filled = fill.apply(payload) else { return .failed(Self.fillFailedLine) }
                call = filled
            }
            onProgress(Self.stepLine(index + 1, of: total, SkillCatalog.named(call.name)?.about ?? call.name))
            if compose != nil || Writer.needsRecipient(call) {
                // A send or a draft: the writer's flow resolves the recipient, writes a reported body from the earlier
                // result, shows a `sends` step's draft and runs the call through `skills`.
                ran.append(call)
                let flow = writer()
                flow.onProgress = { [weak self] line in self?.onProgress(Self.stepLine(index + 1, of: total, line)) }
                let wording = compose != nil ? "reported" : (call.text("wording") ?? "literal")
                switch await flow.run(request: request, body: call.text("body") ?? "", wording: wording, call: call,
                                      context: compose) {
                case .done(let line): results.append(.done(line)); last = line
                case .failed(let line): return .failed(line)
                case .stopped: return .stopped
                }
                continue
            }
            if let line = AnswerQuestion.unsaidReader(call, said: request) { return .failed(line) }
            if let (words, service) = AnswerQuestion.readRecipient(for: call) {
                // A read names a person as spoken: the same recipient step as an answer's read finds the contact.
                let step = RecipientStep(skills: skills, memory: memory, ask: ask,
                                         onProgress: { [weak self] line in self?.onProgress(Self.stepLine(index + 1, of: total, line)) })
                switch await step.resolve(words: words, service: service, contactOnly: true) {
                case .resolved(let r): call = AnswerQuestion.resolvedRead(call, r)
                case .notFound: break
                case .failed(let line): return .failed(line)
                case .cancelled: return .failed(PipelineText.cancelled)
                case .stopped: return .stopped
                }
                if Task.isCancelled { return .stopped }
            }
            ran.append(call)
            var result = await skills.run(call, consent: card, said: request)
            if Task.isCancelled { return .stopped }
            if case .needsChoice(let line, let options) = result {
                guard let picked = await choose(line, options) else { return Task.isCancelled ? .stopped : .failed(Self.noAnswerLine) }
                result = .value(.candidates([picked]), line: picked.label)
            }
            switch result {
            case .failed(let line) where line == ActionExecutor.cancelled: return .stopped
            case .failed(let line): return .failed(line)
            case .needsChoice(let line, _): return .failed(line)
            case .done(let line), .value(_, let line): last = line
            }
            results.append(result)
        }
        return .done(last)
    }

    /// Asks which option, up to `maxQuestions` times; nil on a stop, "cancel" or no clear answer.
    private func choose(_ line: String, _ options: [SkillCandidate]) async -> SkillCandidate? {
        let numbered = options.prefix(5).enumerated().map { "\($0 + 1). \($1.label)" }.joined(separator: ", ")
        for _ in 0..<Self.maxQuestions {
            let question = "\(line): \(numbered)"
            onProgress(question)
            guard let answer = await ask(question), !Task.isCancelled else { return nil }
            switch ChainChoice.reply(answer, options: options.map(\.label)) {
            case .pick(let i): return options[i]
            case .cancel: return nil
            case .unclear: continue
            }
        }
        return nil
    }
}
