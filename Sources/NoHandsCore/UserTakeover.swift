import Foundation
import CoreGraphics

/// The kinds of hardware input the takeover watch reads the age of. Only how long ago one happened, never which key.
public enum InputKind: CaseIterable, Sendable { case key, button, scroll }

/// What NoHands itself posted, on the system uptime clock (seconds), so its own events are not taken for the user's.
public struct OwnInput: Equatable, Sendable {
    public var lastPost: [InputKind: Double] = [:]
    /// Where NoHands last put the pointer, and when.
    public var pointer: CGPoint?
    public var pointerAt: Double?
    public init(lastPost: [InputKind: Double] = [:], pointer: CGPoint? = nil, pointerAt: Double? = nil) {
        self.lastPost = lastPost
        self.pointer = pointer
        self.pointerAt = pointerAt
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
            switch kind {
            case .key: return .key
            case .button: return .button
            case .scroll: return .scroll
            }
        }
        guard let pointer = s.pointer else { return nil }
        let ownMove = own.pointerAt.flatMap { $0 >= start.at ? $0 : nil }
        if let ownMove, s.now - ownMove <= ownWindow { return nil }
        guard let expected = ownMove != nil ? own.pointer : start.pointer else { return nil }
        return hypot(pointer.x - expected.x, pointer.y - expected.y) > pointerSlack ? .pointer : nil
    }
}
