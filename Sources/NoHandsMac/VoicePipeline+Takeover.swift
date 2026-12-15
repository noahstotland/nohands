import Foundation
import NoHandsCore

extension VoicePipeline {
    /// Runs a spoken task while watching for the user's own key press, click, scroll or pointer move, as
    /// `ActionExecutor.watchingForTakeover` does, except that in the conversation loop a takeover pauses the task
    /// (`TaskRunner.takeOver`, NH-227) and the watch starts again when it resumes. A takeover that ended the task says so
    /// on the row, as before.
    func watchingTask(row id: Int, text: String, runner: TaskRunner, _ body: () async -> TaskOutcome) async -> TaskOutcome {
        executor.watcher?.holdFollowing(true)
        defer { executor.watcher?.holdFollowing(false) }
        guard config.stopOnUserInput, let hardware = executor.hardware else { return await body() }
        takeoverEnded = false
        let input = executor.input
        let start: @MainActor () -> Void = { [weak self, weak runner] in
            guard let self else { return }
            if let reason = self.takeoverWatch?.finish() { PipelineLog.info("takeover: \(reason.rawValue)") }
            let watch = UserTakeoverWatch(reader: hardware, own: { input.ownInput() })
            self.takeoverWatch = watch
            watch.start { [weak self, weak runner] in
                guard let self else { return }
                self.executor.releaseHeldButton()   // as a spoken stop does
                self.tookOver = true
                if runner?.takeOver() != true { self.takeoverEnded = true }
            }
        }
        runner.onResume = start
        start()
        let outcome = await body()
        runner.onResume = nil
        if let reason = takeoverWatch?.finish() { PipelineLog.info("takeover: \(reason.rawValue)") }
        takeoverWatch = nil
        if takeoverEnded { overlay.report(id, text: text, status: .stopped(UserTakeover.tookOver)) }
        takeoverEnded = false
        return outcome
    }
}
