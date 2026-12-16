import Foundation

/// When the last screen read may answer a spoken `show numbers` or `click <name>` instead of a new walk (NH-204). Built
/// on NH-200's `NoticeLog.mayReuse`; every rule here only adds conditions. A wrong click is worse than a slow one.
public enum KeptRead {
    /// The stamp for a walk about to start, or nil when the walk must not be kept: the watcher must follow the app in
    /// front and its subscription must already be in place, or a notice before the walk could have been missed.
    public static func stamp(_ log: NoticeLog, frontmost: Int32?, nowMs: Int) -> KeptStamp? {
        guard let pid = log.pid, frontmost == pid, log.isListening else { return nil }
        return KeptStamp(pid: pid, generation: log.generation, atMs: nowMs)
    }

    /// Whether the walk stamped `stamp` may serve now: walked for the same screens, no key press, click or scroll of the
    /// user's own since it began (`inputAgoMs`: how long ago the last one was; nil when it cannot be read), and
    /// `NoticeLog.mayReuse` holds (same app followed and in front, nothing notified since, an app that notifies, not
    /// too old). Apps do not reliably notify a scroll or a key press, so the user's own count as a change.
    public static func mayServe(_ stamp: KeptStamp?, log: NoticeLog, frontmost: Int32?, nowMs: Int, sameScreens: Bool,
                                inputAgoMs: Int? = nil) -> Bool {
        guard let stamp, sameScreens else { return false }
        if let inputAgoMs, inputAgoMs <= nowMs - stamp.atMs { return false }
        return log.mayReuse(stamp, frontmost: frontmost, nowMs: nowMs)
    }

    /// Whether the kept read still stands after the executor ran `action`, whether it worked or failed: only actions
    /// that touch nothing but NoHands's own overlay or state. Apps do not reliably notify a scroll or a key press, and a
    /// pointer move can reveal hover controls.
    public static func stands(after action: Action) -> Bool {
        switch action {
        case .showLabels, .hideOverlay, .showGrid, .zoomGrid, .setMode, .setSpokenFeedback, .adjustLook: true
        default: false
        }
    }

    /// Whether a click resolved on the kept read must read again first: unless the element was found and the click
    /// recheck (NH-195) confirmed it live, read again and resolve on the fresh read.
    public static func mustReadAgain(_ choice: ClickChoice?) -> Bool {
        switch choice {
        case .click, .press: false
        case .fail, nil: true
        }
    }
}
