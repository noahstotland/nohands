import Testing
import NoHandsCore

/// One walk, step by step: (forward, apps front to back, front, seconds, the app expected).
@Test func appCycleWalksLikeHoldingCommandTab() {
    let table: [(Bool, [Int32], Int32?, Double, Int32?)] = [
        (true, [1, 2, 3, 4], 1, 0, 2),          // first step: the app behind the front one
        (true, [2, 1, 3, 4], 2, 2, 3),          // soon after, still in front: keeps walking the first list
        (true, [3, 2, 1, 4], 3, 4, 4),
        (true, [4, 3, 2, 1], 4, 6, 1),          // wraps around
        (false, [1, 4, 3, 2], 1, 8, 4),         // previous steps back along the same list
        (true, [4, 1, 3, 2], 4, 60, 1),         // a pause: fresh from the order now, so back to the last app
        (true, [3, 1, 4, 2], 3, 61, 1),         // switched by hand to 3: fresh from 3
        (false, [1, 3, 4, 2], 1, 62, 3),        // previous right after: back to 3 on the walk's list
        (true, [3, 4], 3, 63, 4),               // 1 and 2 quit mid-walk: they drop out
        (false, [5, 6, 7], 5, 200, 7),          // fresh previous: the app at the back
        (true, [8], 8, 300, nil),               // nothing else open
        (true, [9], nil, 301, nil),
        (true, [10, 11], nil, 302, 11),         // no front app: from the top of the list
    ]
    var cycle = AppCycle()
    for (i, (forward, apps, front, now, expected)) in table.enumerated() {
        #expect(cycle.step(forward: forward, apps: apps, front: front, now: now) == expected, "row \(i)")
    }
}
