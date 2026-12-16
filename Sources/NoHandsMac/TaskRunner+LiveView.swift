import Foundation
import NoHandsCore

// Live view (plan V1): the one start/stop seam. The conversation loop calls `startLiveView()` when a task (or a
// resume after a takeover) begins and `stopLiveView()` when it ends, falls back, fails, is stopped or the user takes
// over. A1/A2's agent harness keeps these two calls; only `agentHarnessSelected` changes to read their key.
extension TaskRunner {
    /// A stream runs for this task: the agent harness on the Claude backend with task screenshots on.
    var liveViewWanted: Bool {
        LiveViewPolicy.runs(backend: config.effectiveBackend, agentHarness: agentHarnessSelected, taskScreenshots: config.taskScreenshots)
    }

    /// Starts the stream on the display of the focused window, when this task wants one. A stream that cannot start
    /// (no Screen Recording grant) leaves the task as it is: its turns go without live frames.
    func startLiveView() async {
        guard liveViewWanted, !isCancelled else { return }
        let capture = liveView ?? LiveCapture()
        liveView = capture
        guard !capture.isRunning else { return }
        if !(await capture.start(display: LiveCapture.display(containing: executor.ax.focusedWindowFrame()))) {
            PipelineLog.info("live view: not started (no Screen Recording grant, or no display)")
        }
        if isCancelled { capture.stop() }
    }

    /// Stops the stream and drops every frame; nothing of the task's frames is kept.
    func stopLiveView() { liveView?.stop() }
}
