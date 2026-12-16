import Foundation

/// The Accessibility notifications the screen watcher subscribes to on the app being driven; raw values are the AX
/// names. Each describes a change to what a screen read contains (focus is a state in the read), so every one
/// invalidates the kept read.
public enum ScreenNotice: String, CaseIterable, Sendable {
    case windowCreated = "AXWindowCreated"
    /// Also sent when a window closes.
    case elementDestroyed = "AXUIElementDestroyed"
    case elementCreated = "AXCreated"
    case focusedWindowChanged = "AXFocusedWindowChanged"
    case focusedElementChanged = "AXFocusedUIElementChanged"
    case valueChanged = "AXValueChanged"
    case titleChanged = "AXTitleChanged"
    case layoutChanged = "AXLayoutChanged"
    case sheetCreated = "AXSheetCreated"
    case menuOpened = "AXMenuOpened"
    case menuClosed = "AXMenuClosed"
    case windowMoved = "AXWindowMoved"
    case windowResized = "AXWindowResized"
    case selectedChildrenChanged = "AXSelectedChildrenChanged"
    /// Tables and lists often send only these when the selection moves (selected is a state in the read).
    case selectedRowsChanged = "AXSelectedRowsChanged"
    case selectedCellsChanged = "AXSelectedCellsChanged"
    case selectedColumnsChanged = "AXSelectedColumnsChanged"
    case mainWindowChanged = "AXMainWindowChanged"
    case windowMiniaturized = "AXWindowMiniaturized"
    case windowDeminiaturized = "AXWindowDeminiaturized"
    case rowCountChanged = "AXRowCountChanged"
    case rowExpanded = "AXRowExpanded"
    case rowCollapsed = "AXRowCollapsed"
    /// Web content, where the app sends it.
    case loadComplete = "AXLoadComplete"
}

/// One notice heard from the followed app: its kind and when (ms, watcher clock). Nothing of the element.
public struct NoticeEvent: Equatable, Sendable {
    public var notice: ScreenNotice
    public var atMs: Int
    public init(notice: ScreenNotice, atMs: Int) { self.notice = notice; self.atMs = atMs }
}

/// When a walk was taken: the app, the log's generation just before the walk began, and the time (ms, watcher clock).
public struct KeptStamp: Equatable, Sendable {
    public var pid: Int32
    public var generation: Int
    public var atMs: Int
    public init(pid: Int32, generation: Int, atMs: Int) {
        self.pid = pid; self.generation = generation; self.atMs = atMs
    }
}

/// What the screen watcher has heard this session. Times are ms on the watcher's clock.
public struct NoticeLog: Equatable, Sendable {
    /// The longest a kept read may be served.
    public static let keptMaxAgeMs = 5000
    static let timesKept = 64

    /// The app the watcher follows.
    public private(set) var pid: Int32?
    /// Bumped by every notice from the followed app and by every change of app.
    public private(set) var generation = 0
    /// The newest notice times from the followed app.
    public private(set) var times: [Int] = []
    /// The same notices with their kinds (plan V4: what an action did, what appeared unasked).
    public private(set) var events: [NoticeEvent] = []
    /// Whether the subscription to the followed app is in place (`listening()`); cleared by a change of app.
    public private(set) var isListening = false
    /// Apps that have sent at least one notice this session.
    private var heard: Set<Int32> = []

    public init() {}

    /// Follows `pid`: a different app bumps the generation and forgets the times.
    public mutating func follow(_ pid: Int32?) {
        guard pid != self.pid else { return }
        self.pid = pid
        generation += 1
        times = []
        events = []
        isListening = false
    }

    /// The subscription to the followed app is in place: its notices will be heard from now on.
    public mutating func listening() { isListening = pid != nil }

    /// A notice from the followed app; one from any other pid (a late one from the app just left) is ignored.
    public mutating func record(_ notice: ScreenNotice, pid: Int32, atMs: Int) {
        guard pid == self.pid else { return }
        heard.insert(pid)
        generation += 1
        times.append(atMs)
        if times.count > Self.timesKept { times.removeFirst(times.count - Self.timesKept) }
        events.append(NoticeEvent(notice: notice, atMs: atMs))
        if events.count > Self.timesKept { events.removeFirst(events.count - Self.timesKept) }
    }

    /// Whether `pid` is the followed app, is being listened to, and has sent a notice this session. An app that was
    /// heard before but whose subscription failed this time does not count: its silence means nothing.
    public func notifies(_ pid: Int32?) -> Bool {
        guard let pid, pid == self.pid else { return false }
        return isListening && heard.contains(pid)
    }

    public func times(since ms: Int) -> [Int] { times.filter { $0 >= ms } }

    /// Whether a walk stamped `stamp` still shows the screen: same app followed and in front, nothing notified since,
    /// an app that does send notices (one that never does never bumps the generation), and not too old.
    public func mayReuse(_ stamp: KeptStamp, frontmost: Int32?, nowMs: Int) -> Bool {
        stamp.pid == pid && frontmost == pid && stamp.generation == generation && notifies(pid)
            && nowMs - stamp.atMs <= Self.keptMaxAgeMs
    }
}

public enum SettleVerdict: Equatable, Sendable {
    /// Ask again at this time.
    case wait(untilMs: Int)
    /// Notices went quiet (or the limit came): read the screen.
    case readNow
    /// No notice came: the step changed nothing the app reports.
    case nothingChanged
    /// The app has never sent a notice: poll as before.
    case poll
}

/// When to read the screen after a step, from the app's notices instead of repeated reads.
public struct NoticeSettle: Equatable, Sendable {
    public static let defaultGraceMs = 300
    public var quietMs: Int
    public var graceMs: Int
    public var limitMs: Int

    public init(quietMs: Int, graceMs: Int = NoticeSettle.defaultGraceMs, limitMs: Int) {
        self.quietMs = quietMs; self.graceMs = graceMs; self.limitMs = limitMs
    }

    /// `startMs`: when the wait began. `notices`: times of the notices that count (from the start of the action, so
    /// some may be before `startMs`). `appNotifies`: whether the app has sent a notice this session.
    public func verdict(startMs: Int, notices: [Int], nowMs: Int, appNotifies: Bool) -> SettleVerdict {
        guard let newest = notices.max() else {
            guard appNotifies else { return .poll }
            let grace = startMs + min(max(0, graceMs), max(0, limitMs))
            return nowMs >= grace ? .nothingChanged : .wait(untilMs: grace)
        }
        let end = startMs + max(0, limitMs)
        // Quiet counts from the start of the wait at the earliest: the last action's own notices may not have
        // arrived yet when it returns.
        let quiet = max(newest, startMs) + max(0, quietMs)
        return nowMs >= min(quiet, end) ? .readNow : .wait(untilMs: min(quiet, end))
    }

    /// Whether a "nothing changed" read after `actions` may be the kept one. Scrolling moves every frame in the read
    /// and apps do not reliably notify it, so after a scroll, a find on the page (which scrolls), a drag or a key
    /// press (Page Down, Space, arrows, Home and End scroll) it may not.
    public static func mayReuse(after actions: [Action]) -> Bool {
        !actions.contains {
            switch $0 {
            case .scroll, .scrollIn, .scrollTo, .findOnPage, .drag, .pressKey: true
            default: false
            }
        }
    }
}
