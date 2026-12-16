import Foundation
import NoHandsCore

/// `privateCompose` (plan L6, decision D5): while Claude runs a task, the executor hands a reported message and a
/// private read's answer to these, which run on the local model. Claude reads only `PrivateCompose.standIn`.
extension VoicePipeline {
    func installPrivateCompose() {
        executor.localCompose = { [weak self] call, said in
            guard let self else { return .failed(ActionExecutor.cancelled) }
            // `writerModel` follows `ModelRoute`: with `privateCompose` the loopback writer on either backend.
            let flow = makeWriterFlow(config)
            switch await flow.run(request: said, body: call.text("body") ?? "", wording: "reported", call: call) {
            case .done(let line): return .done(line)
            case .failed(let line): return .failed(line)
            case .stopped: return .failed(ActionExecutor.cancelled)
            }
        }
        executor.localAnswer = { [weak self] call, result, said in
            guard let self, let step = AnswerStep.plan(said: said, call: call, result: result) else { return false }
            switch step {
            case .tell: return false
            case .show(let data): return executor.answerPanel.show(title: result.line, answer: data)
            case .ask(let prompt):
                guard let answer = try? AnswerPrompt.text(try await routerModel(config).run(prompt)), !Task.isCancelled else { return false }
                return executor.answerPanel.show(title: result.line, answer: answer)
            }
        }
    }
}
