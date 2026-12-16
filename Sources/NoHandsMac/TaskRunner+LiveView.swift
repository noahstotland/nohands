import Foundation
import NoHandsCore

// Live view (plan V1): the one start/stop seam. The conversation loop calls `startLiveView()` when a task (or a
// resume after a takeover) begins and `stopLiveView()` when it ends, falls back, fails, is stopped or the user takes
// over. The condition is `agentHarness` `agent` (plan A1).
extension TaskRunner {
    /// A stream runs for this task: the agent harness on the Claude backend with task screenshots on.
    var liveViewWanted: Bool {
        LiveViewPolicy.runs(backend: config.effectiveBackend, agentHarness: config.agentHarness == .agent, taskScreenshots: config.taskScreenshots)
    }

    /// Starts the stream on the display of the focused window, when this task wants one. A stream that cannot start
    /// (no Screen Recording grant) leaves the task as it is: its turns go without live frames.
    func startLiveView() async {
        guard liveViewWanted, !isCancelled else { return }
        let capture = liveView ?? LiveCapture()
        liveView = capture
        guard !capture.isRunning else { return }
        if !(await capture.start(display: turnDisplay()?.id)) {
            PipelineLog.info("live view: not started (no Screen Recording grant, or no display)")
        }
        if isCancelled { capture.stop() }
    }

    /// Stops the stream and drops every frame; nothing of the task's frames is kept.
    func stopLiveView() {
        liveView?.stop()
        turnMoments = []
    }

    /// The earlier moments for the turn about to be sent, and none left for the next.
    func takeTurnMoments() -> [EarlierMoment] {
        defer { turnMoments = [] }
        return turnMoments
    }

    /// How long a turn waits for the first frame of a display the stream just moved to.
    static let firstFrameWait: Duration = .milliseconds(300)

    /// The display the focused window is mostly on (the main display when there is no window).
    func turnDisplay() -> DisplaySpace? {
        let displays = LiveFrameEncoder.displays()
        return executor.ax.focusedWindowFrame().flatMap { TurnFrame.display(for: $0, in: displays) } ?? displays.first
    }

    /// The agent harness's picture for a turn (V2): the freshest frame of the focused window's display, badges drawn,
    /// or nil to fall back to the window picture (no stream, no frame yet). Secure input and a focused password field
    /// withhold it, as they withhold every frame; an open menu or sheet does not, since the frame shows the display.
    func liveTurnPicture(_ observation: ScreenObservation, secureInput: Bool) async -> VisionInput? {
        guard liveViewWanted, let capture = liveView, capture.isRunning, let display = turnDisplay() else { return nil }
        if let why = ConversationPicture.withheld(observation: observation, secureInput: secureInput),
           why != ConversationPicture.surfaceOpen {
            // Nothing of what the screen showed goes either.
            _ = capture.store.takeKeyframes()
            turnMoments = []
            return .unavailable(why)
        }
        if capture.display != display.id {
            guard await capture.start(display: display.id) else { return nil }
        }
        let waitUntil = ContinuousClock.now + Self.firstFrameWait
        var frame = capture.store.freshest(display: display.id)
        while frame == nil, ContinuousClock.now < waitUntil, !isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
            frame = capture.store.freshest(display: display.id)
        }
        guard let frame else { return nil }
        // What came and went since the last turn's frame (plan V3), cropped, with no badges.
        let moments = capture.store.takeKeyframes().compactMap { LiveFrameEncoder.moment($0, current: frame) }
        turnMoments = Array((turnMoments + moments).suffix(Keyframes.sent))
        var badges: [Int: UIElementInfo] = [:]
        if case .labels(let shown) = overlay.state { badges = shown }
        guard let shot = LiveFrameEncoder.shot(frame, display: display, badges: badges, app: observation.app) else { return nil }
        return .image(shot)
    }
}
