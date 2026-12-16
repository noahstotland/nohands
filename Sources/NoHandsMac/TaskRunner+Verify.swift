import Foundation
import AppKit
import NoHandsCore

// Verify in code and interrupt on surprise (plan V4), agent harness only: the Mac side of `ActionCheck` and
// `Surprise`. Nothing here acts: a check only answers a call, and a surprise only cuts off the reply in flight through
// the same path as the user's words and a takeover (`interrupting`, then the loop's `.interrupted` branch).
extension TaskRunner {
    /// What a check took before its action ran.
    struct PendingCheck {
        var before: LumaThumb?
        var region: CGRect?
        var startMs: Int?
        var background: [ScreenNotice]
    }

    /// How far back the notices that do not count reach: an app that sends a kind all the time (a clock's value)
    /// does not confirm a click with it.
    static let backgroundMs = 3000

    /// The check for `actions` (one call), or nil when it is not checked: not the agent harness, not a press on an
    /// element or a point, or no live frame yet.
    func beginCheck(_ actions: [Action], turn: ConversationTurn) -> PendingCheck? {
        guard agent != nil, actions.count == 1, let action = actions.first, ActionCheck.checks(action),
              let capture = liveView, capture.isRunning, let latest = capture.store.latestThumb() else { return nil }
        var check = PendingCheck(before: latest.thumb, region: nil, startMs: nil, background: [])
        if case .image(let shot)? = turn.picture, shot.wholeDisplay {
            check.region = Self.region(action, labels: turn.labels, overlay: overlay.state, shot: shot)
        }
        if let watcher = observer.watcher {
            let now = watcher.nowMs()
            check.startMs = now
            check.background = watcher.log().events.filter { $0.atMs >= now - Self.backgroundMs && $0.atMs < now }.map(\.notice)
        }
        return check
    }

    /// Where `action` aims, in the live frame's pixels: the element's frame, or around the point (the model's point
    /// is already in those pixels, since the turn's picture is the frame).
    static func region(_ action: Action, labels: [Int: UIElementInfo], overlay: OverlayState, shot: StepScreenshot) -> CGRect? {
        switch action {
        case .click(.point(let p), _, _):
            let r = ActionCheck.pointRadius
            return CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
        case .click(.label(let n), _, _):
            guard let frame = labels[n]?.frame else { return nil }
            let a = ScreenshotGeometry.imagePoint(fromScreen: frame.origin, shot: shot)
            let b = ScreenshotGeometry.imagePoint(fromScreen: CGPoint(x: frame.maxX, y: frame.maxY), shot: shot)
            return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        default:
            return nil
        }
    }

    /// The verdict after the action: waits `ActionCheck.wait`, then compares the newest frame and reads the notices.
    func finishCheck(_ check: PendingCheck) async -> ActionVerdict {
        await sleep(ActionCheck.wait)
        guard !isCancelled else { return .unknown }
        let after = liveView?.store.latestThumb()
        var notices: [ScreenNotice] = []
        if let start = check.startMs, let watcher = observer.watcher {
            notices = watcher.log().events.filter { $0.atMs >= start }.map(\.notice)
        }
        return ActionCheck.verdict(ActionEvidence(before: check.before, after: after?.thumb, busy: after?.busy,
                                                  region: check.region, notices: notices, background: check.background))
    }

    /// Notes when the agent's last action ended, on the watcher's clock: the grace a surprise waits out.
    func actionEnded(expect: ExpectedOutcome?) {
        lastActionEndMs = observer.watcher?.nowMs() ?? lastActionEndMs
        lastActionExpected = expect != nil
    }

    /// Watches for a surprise while the turn's reply streams, every 100 ms; nil off the agent harness or without a
    /// screen watcher. The caller cancels it when the stream ends.
    func watchForSurprise(_ turn: ConversationTurn) -> Task<Void, Never>? {
        guard agent != nil, let watcher = observer.watcher else { return nil }
        let own = ProcessInfo.processInfo.processIdentifier
        func front() -> Int32? { watcher.frontmostPID().flatMap { $0 == own ? nil : $0 } }
        let since = watcher.nowMs(), first = front(), app = turn.observation.app
        return Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled, self.streaming, !self.interrupting, !self.isCancelled else { return }
                let now = front()
                let name = now.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
                if let line = Surprise.line(events: watcher.log().events, sinceMs: since, nowMs: watcher.nowMs(),
                                            lastActionEndMs: self.lastActionEndMs, expected: self.lastActionExpected, acting: self.executing,
                                            frontAtStart: first, frontNow: now, frontName: name, app: app,
                                            inARow: self.surprisesInARow, inTask: self.surprisesInTask) {
                    self.interruptForSurprise(line)
                    return
                }
            }
        }
    }

    /// Cuts off the reply in flight because the screen changed under it. An action that runs now finishes first (a
    /// half-typed text or a half-done drag is worse than either); no later call of the reply runs.
    func interruptForSurprise(_ line: String) {
        guard streaming, !interrupting else { return }
        PipelineLog.info("task: interrupted on a surprise", detail: line)
        surprise = line
        surprisesInARow += 1
        surprisesInTask += 1
        interrupting = true
        if !executing { inFlight?.cancel() }
    }
}
