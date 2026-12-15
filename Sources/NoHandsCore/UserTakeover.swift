import Foundation
import CoreGraphics

/// The kinds of hardware input the takeover watch reads the age of. Only how long ago one happened, never which key.
public enum InputKind: CaseIterable, Sendable { case key, button, scroll }

/// One event NoHands posted (or had another process post for it).
public enum OwnPost: Equatable, Sendable {
    case key, buttonDown, buttonUp, scroll
    case pointer(CGPoint)
    /// agent-desktop starts acting for NoHands (it posts from its own process, so nothing else is recorded): input
    /// from now until `delegated` is NoHands's.
    case delegating
    /// agent-desktop acted for NoHands from `start` to now; the pointer is expected where it is now (`at`).
    case delegated(start: Double, at: CGPoint?)
}

/// What NoHands itself posted, on the system uptime clock (seconds), so its own events are not taken for the user's.
public struct OwnInput: Equatable, Sendable {
    public var lastPost: [InputKind: Double] = [:]
    /// Where NoHands last put the pointer, and when.
    public var pointer: CGPoint?
    public var pointerAt: Double?
    /// The last span another process acted for NoHands; open-ended (to infinity) while it still acts.
    public var delegated: ClosedRange<Double>?
    public init(lastPost: [InputKind: Double] = [:], pointer: CGPoint? = nil, pointerAt: Double? = nil,
                delegated: ClosedRange<Double>? = nil) {
        self.lastPost = lastPost
        self.pointer = pointer
        self.pointerAt = pointerAt
        self.delegated = delegated
    }

    /// Records a post made at `now`. A button's up is not recorded: the clock read is time since the last *down*, and
    /// a down held long before its up (a drag, a held click) must stay NoHands's own.
    public mutating func record(_ post: OwnPost, now: Double) {
        switch post {
        case .key: lastPost[.key] = now
        case .buttonDown: lastPost[.button] = now
        case .buttonUp: break
        case .scroll: lastPost[.scroll] = now
        case .pointer(let p): pointer = p; pointerAt = now
        case .delegating: delegated = now...Double.infinity
        case .delegated(let start, let at):
            delegated = min(start, now)...now
            if let at { pointer = at; pointerAt = now }
        }
    }
}

/// One poll: the uptime now, how many seconds ago the last hardware event of each kind happened, and the pointer.
public struct TakeoverSample: Equatable, Sendable {
    public var now: Double
    public var ages: [InputKind: Double]
    public var pointer: CGPoint?
    public init(now: Double, ages: [InputKind: Double], pointer: CGPoint?) {
        self.now = now
        self.ages = ages
        self.pointer = pointer
    }
}

/// Where the watch began: the uptime and the pointer then.
public struct TakeoverStart: Equatable, Sendable {
    public var at: Double
    public var pointer: CGPoint?
    public init(at: Double, pointer: CGPoint?) {
        self.at = at
        self.pointer = pointer
    }
}

public enum TakeoverReason: String, Equatable, Sendable { case key, button, scroll, pointer }

/// Whether the user is using the keyboard, mouse or trackpad while a task runs. There is no event tap (the security
/// rules forbid a global hook): the caller polls the system's time-since-last-event clocks and the pointer, and this
/// tells the app's own posted events apart by when and where it posted them.
public enum UserTakeover {
    /// An event this long after NoHands posted one of the same kind is NoHands's own.
    public static let ownWindow = 0.25
    /// The clocks can stamp a posted event a moment before the post call returns.
    public static let ownLead = 0.05
    /// How far the pointer may sit from where it should be before it counts as moved by hand (points).
    public static let pointerSlack: CGFloat = 10
    /// The prompt row's text after a takeover.
    public static let tookOver = "you took over"

    public static func detect(_ s: TakeoverSample, own: OwnInput, start: TakeoverStart) -> TakeoverReason? {
        for kind in InputKind.allCases {
            guard let age = s.ages[kind], age.isFinite, age >= 0 else { continue }
            let at = s.now - age
            guard at > start.at else { continue }
            if let posted = own.lastPost[kind], at >= posted - ownLead, at <= posted + ownWindow { continue }
            if let span = own.delegated, at >= span.lowerBound - ownLead, at <= span.upperBound + ownWindow { continue }
            switch kind {
            case .key: return .key
            case .button: return .button
            case .scroll: return .scroll
            }
        }
        guard let pointer = s.pointer else { return nil }
        if let span = own.delegated, s.now <= span.upperBound + ownWindow { return nil }
        let ownMove = own.pointerAt.flatMap { $0 >= start.at ? $0 : nil }
        if let ownMove, s.now - ownMove <= ownWindow { return nil }
        guard let expected = ownMove != nil ? own.pointer : start.pointer else { return nil }
        return hypot(pointer.x - expected.x, pointer.y - expected.y) > pointerSlack ? .pointer : nil
    }
}
