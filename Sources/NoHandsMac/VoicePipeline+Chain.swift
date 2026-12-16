import Foundation
import NoHandsCore

/// Chains on the local path (plan L4): the router returned two or three skills where a later one uses an earlier
/// result. `ChainFlow` runs them; the fill call uses the router's model, a send or a composed body the writer's flow.
extension VoicePipeline {
    func runChain(_ chain: SkillChain, said: String, row: Int, text: String, config: AppConfig) async -> PromptStatus {
        overlay.report(row, text: text, status: .running(PipelineText.working))
        let flow = ChainFlow(skills: executor.skills, card: skillConsent, filler: routerModel(config), memory: memory,
                             writer: { [unowned self] in makeWriterFlow(config) },
                             ask: { [weak self] line in await self?.askUser(line) })
        flow.onProgress = { [weak self] line in self?.overlay.report(row, text: text, status: .running(line)) }
        switch await flow.run(chain, request: said) {
        case .done(let line): return .done(line)
        case .failed(let line): return .failed(line)
        case .stopped: return .stopped(PipelineText.stopped)
        }
    }
}
