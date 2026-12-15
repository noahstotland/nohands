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
    /// A task starts (true) or ends (false): while one runs, the command-mode follower does not move the
    /// subscription (NH-204).
    @MainActor func holdFollowing(_ held: Bool)
}

extension ScreenWatching {
    @MainActor public func holdFollowing(_ held: Bool) {}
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
        let started = follow()
        // A subscription the command-mode follower started since the last ask counts as started now: the task loop
        // must not take an app switch's silence for "nothing changed" (NH-204).
        defer { subscription.startedUnseen = false }
        return started || subscription.startedUnseen
    }

    /// Command mode (NH-204): points the subscription at the frontmost app as `followFrontmost()` does (the app that
    /// lost focus is unsubscribed first; NoHands itself is never subscribed). The next `followFrontmost()` reports a
    /// subscription started here.
    /// Does nothing while a task runs (`isHeld`).
    @MainActor public func followInBackground() {
        guard !isHeld else { return }
        if follow() { subscription.startedUnseen = true }
    }

    /// While a task runs only the task loop moves the subscription, so a step's settle is judged on the app it acted in
    /// (NH-200). `FrontmostFollower` waits for the hold to end.
    @MainActor public func holdFollowing(_ held: Bool) {
        subscription.holds = max(0, subscription.holds + (held ? 1 : -1))
    }

    /// A task is running (`holdFollowing`): the background follow waits.
    @MainActor public var isHeld: Bool { subscription.holds > 0 }

    /// True when the subscription was started just now (another app, or a retry).
    @MainActor private func follow() -> Bool {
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
    /// The notices that registered, so `stop` removes only those; whether the source is on the run loop.
    private var registered: [ScreenNotice] = []
    private var sourceAdded = false
    /// Set when `followInBackground()` started a subscription the task loop has not been told about yet.
    var startedUnseen = false
    /// Running tasks (`holdFollowing`).
    var holds = 0

    nonisolated init() {}

    /// The notices an app must accept for its silence to mean "nothing changed".
    static let required: [ScreenNotice] = [.valueChanged, .focusedElementChanged, .elementDestroyed]
    /// Seconds a registration may wait for the app (`AXQuery` uses 0.05 for reads).
    static let messagingTimeout: Float = 0.25

    /// Subscribes to every `ScreenNotice` of `pid`, after dropping the previous app's; true when the `required`
    /// ones registered. Without Accessibility permission, or for an app still launching, the observer cannot be
    /// created or registered, nothing is heard, the step polls, and the next settle tries again.
    func watch(pid: Int32?, context: UnsafeMutableRawPointer) -> Bool {
        stop()
        guard let pid else { return false }
        var created: AXObserver?
        guard AXObserverCreate(pid, screenNoticeCallback, &created) == .success, let created else { return false }
        let app = AXUIElementCreateApplication(pid)
        // Each registration is a round trip to the app on the main thread: a hung app must cost a few short waits.
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        func add(_ notice: ScreenNotice) -> Bool {
            guard AXObserverAddNotification(created, app, notice.rawValue as CFString, context) == .success else { return false }
            registered.append(notice)
            return true
        }
        (observer, self.app) = (created, app)
        // The required ones first: when one fails, stop before trying the rest.
        guard Self.required.allSatisfy(add) else { stop(); return false }
        for notice in ScreenNotice.allCases where !Self.required.contains(notice) { _ = add(notice) }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        sourceAdded = true
        return true
    }

    private func stop() {
        guard let observer, let app else { return }
        // An app that stopped answering (often why the user left it) costs one timeout, not one per notice.
        for notice in registered where AXObserverRemoveNotification(observer, app, notice.rawValue as CFString) == .cannotComplete {
            break
        }
        if sourceAdded { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        (self.observer, self.app, registered, sourceAdded) = (nil, nil, [], false)
    }
}

/// Keeps the screen watcher on the frontmost app in command mode (NH-204), so `show numbers` and `click <name>` can
/// tell an unchanged screen. On each app activation it moves the subscription 100 ms later on the main actor, replacing
/// a follow still pending, so a burst of activations costs one subscription and none runs inside the activation
/// callback. While a task runs it waits for the task to end (the task loop moves the subscription then). Observes
/// `NSWorkspace` activations only: no event tap, no input.
@MainActor public final class FrontmostFollower {
    static let delay: Duration = .milliseconds(100)
    static let heldRecheck: Duration = .milliseconds(250)
    private let watcher: ScreenWatcher
    private var activations: (any NSObjectProtocol)?
    private var pending: Task<Void, Never>?

    public init(watcher: ScreenWatcher = .shared) { self.watcher = watcher }

    /// On: follow the frontmost app now and after every activation. Off: stop following (the subscription stays, as
    /// NH-200 leaves it after a task).
    public var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            if isEnabled { start() } else { stop() }
        }
    }

    private func start() {
        activations = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule() }
        }
        schedule()
    }

    private func stop() {
        pending?.cancel()
        pending = nil
        if let activations { NSWorkspace.shared.notificationCenter.removeObserver(activations) }
        activations = nil
    }

    private func schedule() {
        pending?.cancel()
        pending = Task { [weak self, watcher] in
            try? await Task.sleep(for: Self.delay)
            while !Task.isCancelled, watcher.isHeld { try? await Task.sleep(for: Self.heldRecheck) }
            guard !Task.isCancelled, self?.isEnabled == true else { return }
            watcher.followInBackground()
        }
    }
}
