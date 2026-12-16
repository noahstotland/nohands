import Foundation
import CoreGraphics
import os
import Carbon
import NoHandsCore

/// Builds a `ScreenObservation` of the frontmost app. Only collects; titles/URLs are untrusted and
/// are sanitized by the request builder.
public struct ScreenObserver: Sendable {
    private let ax: any ElementProviding
    private let maxElements: Int
    private let harness: (any DesktopHarness)?
    private let snapshotTimeoutMs: Int
    private let audio: any AudioOutputProbing
    /// The app's Accessibility notices (NH-200); nil keeps every read a fresh walk.
    public let watcher: (any ScreenWatching)?
    /// The last native walk, shared by copies of this observer; served again only on request (`reuse`).
    private let kept = OSAllocatedUnfairLock<KeptWalk?>(initialState: nil)
    /// Overlay surfaces agent-desktop can snapshot; while one is open the window behind it is the wrong target.
    static let overlaySurfaces: [String: DesktopSurface] = ["menu": .menu, "sheet": .sheet, "alert": .alert, "popover": .popover]

    public init(ax: any ElementProviding, maxElements: Int, harness: (any DesktopHarness)? = nil, snapshotTimeoutMs: Int = 3000,
                audio: any AudioOutputProbing = AudioOutputProbe(), watcher: (any ScreenWatching)? = nil) {
        self.ax = ax
        self.watcher = watcher
        self.maxElements = maxElements
        self.harness = harness
        self.snapshotTimeoutMs = snapshotTimeoutMs
        self.audio = audio
    }

    /// The same reader with another element cap: a hand-off to Claude (plan L6) reads with Claude's cap.
    public func capped(_ maxElements: Int) -> ScreenObserver {
        ScreenObserver(ax: ax, maxElements: maxElements, harness: harness, snapshotTimeoutMs: snapshotTimeoutMs, audio: audio,
                       watcher: watcher)
    }

    /// `labels` holds exactly the elements listed in the observation (those `ElementRules.keeps` keeps, first
    /// `maxElements` in listing order). While number badges are shown (`overlay` is `.labels`), the badges' own
    /// elements and numbers are used, so a number the model picks is the one the user sees. Off the main actor, pass
    /// `screens` (from `screenRects()`, read on the main actor); nil reads them here.
    public func observe(mode: Mode, overlay: OverlayState,
                        screens: [CGRect]? = nil) -> (observation: ScreenObservation, labels: [Int: UIElementInfo]) {
        let r = observeNative(mode: mode, overlay: overlay, screens: screens)
        return (r.observation, r.labels)
    }

    /// The native walk; `all` is every element it found, before the keep filter and the cap.
    /// `menuBarLast` (the task loop) numbers the menu bar after the page's elements; badges already showing keep the
    /// numbers the user can see.
    private func observeNative(mode: Mode, overlay: OverlayState, screens: [CGRect]?, menuBarLast: Bool = false,
                               limit: Int? = nil, reuse: Bool = false)
        -> (observation: ScreenObservation, labels: [Int: UIElementInfo], all: [UIElementInfo]) {
        let cap = limit ?? maxElements
        var r: (observation: ScreenObservation, labels: [Int: UIElementInfo])
        let all: [UIElementInfo]
        if case .labels(let badges) = overlay {
            let app = ax.frontmostAppName() ?? "", window = ax.focusedWindowTitle() ?? "", url = ax.webURL()
            all = badges.keys.sorted().compactMap { badges[$0] }
            let kept = badges.filter { Self.keeps($0.value) }
            let listed = kept.keys.sorted().prefix(cap)
            let labels = Dictionary(uniqueKeysWithValues: listed.compactMap { n in kept[n].map { (n, $0) } })
            var o = ScreenObservation(app: app, windowTitle: window, url: url, mode: mode, overlay: overlay.kindName,
                                      elements: listed.compactMap { n in kept[n].map { Self.observed(n, $0) } })
            o.leftOut = kept.count - labels.count
            r = (o, labels)
        } else {
            let walked = walkNative(screens: screens, reuse: reuse)
            all = LabelAssigner.ordered(walked.elements)
            r = Self.listNative(all, complete: walked.complete, app: walked.app, windowTitle: walked.window, url: walked.url,
                                mode: mode, overlay: overlay, limit: cap, menuBarLast: menuBarLast)
        }
        r.observation.menuBarTitles = all.filter { LabelAssigner.isMenuBarItem($0) && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map(\.title)
        return (r.observation, r.labels, all)
    }

    /// A native walk and the app, window and URL it was read under (NH-200 keeps the last one).
    struct KeptWalk: Sendable {
        var app: String
        var window: String
        var url: String?
        var elements: [UIElementInfo]
        var complete: Bool
        var stamp: KeptStamp?
        var screens: [CGRect]?
    }

    /// Walks the frontmost app, or returns the kept walk when `reuse` is asked, it was walked for the same `screens`,
    /// and the watcher says nothing was notified since in the same app (`NoticeLog.mayReuse`). A fresh walk is kept,
    /// stamped with the log as it was before the walk began, so a notice during the walk leaves it stale.
    private func walkNative(screens: [CGRect]?, reuse: Bool) -> KeptWalk {
        if reuse, let watcher, let screens, let k = kept.withLock({ $0 }), let stamp = k.stamp, k.screens == screens,
           watcher.log().mayReuse(stamp, frontmost: watcher.frontmostPID(), nowMs: watcher.nowMs()) {
            return k
        }
        var stamp: KeptStamp?
        if let watcher, screens != nil {
            let log = watcher.log(), at = watcher.nowMs()
            // A walk of another app than the one followed must never be kept under the followed app's pid.
            if let pid = log.pid, watcher.frontmostPID() == pid { stamp = KeptStamp(pid: pid, generation: log.generation, atMs: at) }
        }
        let app = ax.frontmostAppName() ?? "", window = ax.focusedWindowTitle() ?? "", url = ax.webURL()
        let walked: (elements: [UIElementInfo], complete: Bool)
        if let reporting = ax as? any WalkReporting {
            let w = reporting.walk(screens: screens ?? ax.screenRectsCG())
            walked = (w.elements, w.report.complete)
        } else {
            walked = (screens.map { ax.actionableElements(screens: $0) } ?? ax.actionableElements(), true)
        }
        // The front app may have changed during the walk: then it is not the stamped app's walk.
        if let pid = stamp?.pid, watcher?.frontmostPID() != pid { stamp = nil }
        let fresh = KeptWalk(app: app, window: window, url: url, elements: walked.elements, complete: walked.complete,
                             stamp: stamp, screens: screens)
        if watcher != nil { kept.withLock { $0 = fresh } }
        return fresh
    }

    /// The native observation of a walk's elements in listing order (`LabelAssigner.ordered`): those
    /// `ElementRules.keeps` keeps, the menu bar after the rest when `menuBarLast`, numbered from 1 and capped at
    /// `limit`. `leftOut` counts what the cap cut; `complete` is the walk's.
    public static func listNative(_ ordered: [UIElementInfo], complete: Bool, app: String, windowTitle: String, url: String?,
                                  mode: Mode, overlay: OverlayState, limit: Int, menuBarLast: Bool)
        -> (observation: ScreenObservation, labels: [Int: UIElementInfo]) {
        var kept = ordered.filter(keeps)
        if menuBarLast { kept = kept.filter { !LabelAssigner.isMenuBarItem($0) } + kept.filter(LabelAssigner.isMenuBarItem) }
        let listed = Array(kept.prefix(max(0, limit)))
        var labels: [Int: UIElementInfo] = [:]
        for (i, e) in listed.enumerated() { labels[i + 1] = e }
        var o = ScreenObservation(app: app, windowTitle: windowTitle, url: url, mode: mode, overlay: overlay.kindName,
                                  elements: listed.enumerated().map { observed($0.offset + 1, $0.element) })
        o.leftOut = kept.count - listed.count
        o.complete = complete
        return (o, labels)
    }

    static func keeps(_ e: UIElementInfo) -> Bool { ElementRules.keeps(role: e.role, title: e.title) }

    /// The model's line for an element: role without `AX`, lower case; title, value, states and hint as read.
    static func observed(_ n: Int, _ e: UIElementInfo) -> ObservedElement {
        var role = e.role.lowercased()
        if role.hasPrefix("ax") { role.removeFirst(2) }
        return ObservedElement(number: n, role: role, title: e.title, value: e.value, states: e.states, near: e.near)
    }

    /// The task loop's observation. `harnessKind` is the task's harness (chosen once with `probe()`): with
    /// `.agentDesktop` and no badge overlay, elements come from an agent-desktop snapshot of the frontmost app, or
    /// of the overlay surface (sheet, menu, alert, popover) the last action left open. When agent-desktop cannot
    /// read the window the native walk is used for this observation, but `observation.harness` stays the task's.
    /// `fromHarness` says whether agent-desktop supplied the elements (the task loop's first observation uses it to
    /// decide the task's harness).
    /// `surfaces` are the overlays the last action left open (`DesktopHarness.takeOpenSurfaces()`, read once per
    /// settle by the caller so every poll of that settle targets the same surface); nil reads them here.
    /// `limit` replaces the usual element cap for this observation (a running plan reads more than the model is sent).
    /// `found` is the element a find just scrolled to: it is listed first, as number 1 (see `PageFind.pinFirst`),
    /// unless number badges are showing, whose numbers the user can see.
    /// `reuse` lets the native walk be the kept one when the watcher heard nothing since (see `walkNative`); only the
    /// task loop's settle asks for it.
    public func observe(mode: Mode, overlay: OverlayState, screens: [CGRect]? = nil, harnessKind: HarnessKind,
                        readings: [String] = [], surfaces: [String]? = nil, limit: Int? = nil,
                        found: UIElementInfo? = nil, reuse: Bool = false) async -> (observation: ScreenObservation, labels: [Int: UIElementInfo], fromHarness: Bool) {
        var result: (observation: ScreenObservation, labels: [Int: UIElementInfo])
        var every: [UIElementInfo]
        var fromHarness = false
        if harnessKind == .agentDesktop, let harness, overlay.kindName != "labels" {
            let app = ax.frontmostAppName() ?? ""
            // agent-desktop reports the closed Apple menu as an open menu (NH-185): skip a surface whose snapshot is
            // closed, and read the window when none is left.
            let reported = (surfaces ?? harness.takeOpenSurfaces()).compactMap { Self.overlaySurfaces[$0] }
            var surface: DesktopSurface?
            var shot: DesktopSnapshot?
            for s in reported {
                let candidate = await harness.snapshot(app: app, surface: s, timeoutMs: snapshotTimeoutMs)
                if candidate?.isClosedSurface == true { continue }
                (surface, shot) = (s, candidate)
                break
            }
            if surface == nil { shot = await harness.snapshot(app: app, surface: nil, timeoutMs: snapshotTimeoutMs) }
            if let snap = shot {
                result = Self.list(snap, app: app, windowTitle: ax.focusedWindowTitle() ?? snap.windowTitle ?? "",
                                   url: ax.webURL(), mode: mode, overlay: overlay, limit: limit ?? maxElements)
                result.observation.surface = surface?.rawValue
                every = snap.elements
                fromHarness = true
            } else {
                let native = observeNative(mode: mode, overlay: overlay, screens: screens, menuBarLast: true, limit: limit, reuse: reuse)
                (result, every) = ((native.observation, native.labels), native.all)
            }
        } else {
            let native = observeNative(mode: mode, overlay: overlay, screens: screens, menuBarLast: true, limit: limit, reuse: reuse)
            (result, every) = ((native.observation, native.labels), native.all)
        }
        if let found, overlay.kindName != "labels" { result = Self.pinned(result, found: found, limit: limit ?? maxElements) }
        // Player controls are looked for among every element found; the audio hint only when there is none.
        result.observation.media = MediaSignal.state(elements: every, audioPlaying: audio.isPlaying)
        result.observation.harness = harnessKind
        let browser = ax.browserWindows()
        result.observation.browserWindows = browser?.windows
        result.observation.browserApp = browser?.app
        result.observation.readings = readings
        return (result.observation, result.labels, fromHarness)
    }

    /// The listed elements with `found` as number 1 and the rest after it in order, cut at `limit`.
    static func pinned(_ r: (observation: ScreenObservation, labels: [Int: UIElementInfo]), found: UIElementInfo,
                       limit: Int) -> (observation: ScreenObservation, labels: [Int: UIElementInfo]) {
        let labels = PageFind.pinFirst(r.labels, found: found, limit: limit)
        var observation = r.observation
        observation.elements = labels.keys.sorted().compactMap { n in labels[n].map { observed(n, $0) } }
        return (observation, labels)
    }

    /// The focused text area or field's text for the agent harness's element list (plan V5): withheld under secure
    /// input or a focused password field (`ConversationPicture.secretFocus`, the picture rule), nil when no text has
    /// focus. `AXQuery.focusedText` refuses a password field on its own too, so a focus that moved since `observation`
    /// still reads nothing secret. `secureInput` defaults to the system's state. Call off the main actor: it makes
    /// Accessibility calls.
    public func focusRead(observation: ScreenObservation, secureInput: Bool = IsSecureEventInputEnabled()) -> FocusRead? {
        if let why = ConversationPicture.secretFocus(observation: observation, secureInput: secureInput) { return .withheld(why) }
        guard ax.isTextFocused(), let text = ax.focusedText() else { return nil }
        return .text(text.value, caret: text.selection.location)
    }

    /// The usual element cap.
    public var elementCap: Int { maxElements }

    /// The frontmost browser's windows and tabs, read again on their own (the task runner's second look at a
    /// browser it first saw late).
    public func browserWindows() -> (app: String, windows: [BrowserWindow])? { ax.browserWindows() }

    /// Whether agent-desktop can read the frontmost app right now; decides a task's harness.
    public func probe() async -> Bool {
        guard let harness else { return false }
        return await harness.snapshot(app: ax.frontmostAppName() ?? "", surface: nil, timeoutMs: snapshotTimeoutMs) != nil
    }

    /// Numbers the snapshot's listable elements 1…N in snapshot (depth-first) order, up to `limit`; `leftOut` counts
    /// the rest, and `complete` is the snapshot's.
    public static func list(_ snap: DesktopSnapshot, app: String, windowTitle: String, url: String?, mode: Mode,
                     overlay: OverlayState, limit: Int) -> (observation: ScreenObservation, labels: [Int: UIElementInfo]) {
        var listed: [ObservedElement] = []
        var labels: [Int: UIElementInfo] = [:]
        let listable = snap.elements.filter(DesktopSnapshot.listable)
        for e in listable.prefix(max(0, limit)) {
            let n = listed.count + 1
            listed.append(ObservedElement(number: n, role: e.role.lowercased(), title: e.title, value: e.value, states: e.states))
            var kept = e
            kept.id = n
            labels[n] = kept
        }
        var observation = ScreenObservation(app: app, windowTitle: windowTitle, url: url, mode: mode,
                                            overlay: overlay.kindName, elements: listed)
        observation.leftOut = listable.count - listed.count
        observation.complete = snap.complete
        return (observation, labels)
    }

    /// Forgets the browser window and tab ids handed out during a task.
    public func resetBrowserTokens() { ax.resetBrowserTokens() }

    /// True once right after an observation first exposed a Chromium page tree: observe again before trusting it.
    public func didJustExpose() -> Bool { ax.didJustExpose() }

    /// The frontmost app and its focused window's frame, as the vision fallback's window check needs them.
    public func frontWindow() -> (app: String, frame: CGRect?) { (ax.frontmostAppName() ?? "", ax.focusedWindowFrame()) }

    /// Screen rects in CG coordinates. Call on the main actor (reads NSScreen).
    public func screenRects() -> [CGRect] { ax.screenRectsCG() }
}
