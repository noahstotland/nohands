import Foundation

/// "next app" and "previous app": one step through the open apps, the way holding command-tab and tapping tab does.
/// The first step takes the apps front to back and moves one along; steps that follow soon after, while the app the
/// last step brought forward is still in front, keep walking that same list, so "next app" three times reaches the
/// fourth app instead of bouncing between two. A pause, or switching apps any other way, starts over from the order
/// the apps are in then.
public struct AppCycle: Sendable {
    /// How long after a step the next one still continues the walk, in seconds.
    public static let continueWithin: Double = 30

    private var order: [Int32] = []
    private var last: (pid: Int32, at: Double)?

    public init() {}

    /// The app (pid) to bring forward. `apps` are the open apps front to back, `front` the app in front now (nil when
    /// none), `now` a clock in seconds. Nil when there is no other app to go to.
    public mutating func step(forward: Bool, apps: [Int32], front: Int32?, now: Double) -> Int32? {
        let open = Set(apps)
        if let last, now - last.at <= Self.continueWithin, last.pid == front, open.contains(last.pid) {
            order = order.filter(open.contains)   // apps quit since the walk began drop out; new ones wait for a fresh walk
        } else {
            var fresh: [Int32] = []
            for pid in (front.map { [$0] } ?? []) + apps where !fresh.contains(pid) { fresh.append(pid) }
            order = fresh
        }
        guard order.count > 1 else { last = nil; return nil }
        let here = front.flatMap { order.firstIndex(of: $0) } ?? 0
        let target = order[(here + (forward ? 1 : order.count - 1)) % order.count]
        last = (target, now)
        return target
    }
}
