import Foundation
import AppKit
import ApplicationServices
import os
import NoHandsCore

/// Hears the Accessibility notifications of the app being driven, so the task loop can settle when they go quiet
/// and skip a walk when nothing changed. Not an input hook: it reads no keyboard or mouse events and no element
/// contents, only which notice came from which app and when.
public protocol ScreenWatching: Sendable {
    /// Points the subscription at the frontmost app, retrying one that failed before. True when the subscription
    /// was started just now (another app, or a retry): notices sent before that were missed.
    @MainActor func followFrontmost() -> Bool
    /// A copy of what has been heard.
    func log() -> NoticeLog
    /// Now, in ms on the clock the log's times use.
    func nowMs() -> Int
    /// The frontmost app's pid, read now (any thread).
    func frontmostPID() -> Int32?
}

/// The one watcher of the process: the AX callback's context pointer is this object, so it must never go away.
public final class ScreenWatcher: ScreenWatching {
    public static let shared = ScreenWatcher()

    private let state = OSAllocatedUnfairLock(initialState: NoticeLog())
    private let origin = ContinuousClock.now
    private let subscription = Subscription()
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    private init() {}

    @MainActor public func followFrontmost() -> Bool {
        let front = frontmostPID()
        let pid = front == ownPID ? nil : front
        let (moved, listening) = state.withLock { log in
            let before = log.pid
            log.follow(pid)
            return (before != pid, log.isListening)
        }
        guard moved || !listening else { return false }
        if subscription.watch(pid: pid, context: Unmanaged.passUnretained(self).toOpaque()) {
            state.withLock { if $0.pid == pid { $0.listening() } }
        }
        return true
    }

    public func log() -> NoticeLog { state.withLock { $0 } }

    public func nowMs() -> Int { Int(origin.duration(to: .now) / .milliseconds(1)) }

    public func frontmostPID() -> Int32? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    /// From the AX callback, on the main run loop.
    fileprivate func heard(_ name: String, pid: Int32) {
        guard let notice = ScreenNotice(rawValue: name) else { return }
        let at = nowMs()
        state.withLock { $0.record(notice, pid: pid, atMs: at) }
    }
}

/// Records one notice: the element's pid (read locally, no message to the app) and the notice's name, nothing else.
private func screenNoticeCallback(_ observer: AXObserver, _ element: AXUIElement, _ name: CFString,
                                  _ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success else { return }
    Unmanaged<ScreenWatcher>.fromOpaque(context).takeUnretainedValue().heard(name as String, pid: pid)
}

/// The `AXObserver` for one app, with its run-loop source on the main run loop (the app and the CLI both run an
/// `NSApplication` loop). Lives on the main actor; never handed elsewhere.
@MainActor private final class Subscription {
    private var observer: AXObserver?
    private var app: AXUIElement?

    nonisolated init() {}

    /// The notices an app must accept for its silence to mean "nothing changed".
    static let required: [ScreenNotice] = [.valueChanged, .focusedElementChanged, .elementDestroyed]

    /// Subscribes to every `ScreenNotice` of `pid`, after dropping the previous app's; true when the `required`
    /// ones registered. Without Accessibility permission, or for an app still launching, the observer cannot be
    /// created or registered, nothing is heard, the step polls, and the next settle tries again.
    func watch(pid: Int32?, context: UnsafeMutableRawPointer) -> Bool {
        stop()
        guard let pid else { return false }
        var created: AXObserver?
        guard AXObserverCreate(pid, screenNoticeCallback, &created) == .success, let created else { return false }
        let app = AXUIElementCreateApplication(pid)
        var accepted: Set<ScreenNotice> = []
        for notice in ScreenNotice.allCases
        where AXObserverAddNotification(created, app, notice.rawValue as CFString, context) == .success {
            accepted.insert(notice)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        (observer, self.app) = (created, app)
        guard accepted.isSuperset(of: Self.required) else { stop(); return false }
        return true
    }

    private func stop() {
        guard let observer, let app else { return }
        for notice in ScreenNotice.allCases { _ = AXObserverRemoveNotification(observer, app, notice.rawValue as CFString) }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        (self.observer, self.app) = (nil, nil)
    }
}
