import Testing
@testable import NoHandsCore

@Test func aStopSurvivesAFullQueueAndOtherDropsAreReported() {
    var q = BoundedQueue<String>(capacity: 2)
    // (item, priority, what the push reports dropped)
    let steps: [(String, BoundedQueue<String>.Priority, [String])] = [
        ("open mail", .normal, []), ("new tab", .normal, []),
        ("stop", .keep, ["open mail"]),            // full: the oldest normal item goes, the stop stays
        ("go back", .normal, ["new tab"]),
        ("stop it", .keep, ["go back"]),
        ("scroll down", .normal, ["scroll down"]), // only stops are queued: they are never dropped
        ("partial 1", .latest, []), ("partial 2", .latest, []),   // partials replace each other, silently
    ]
    for (item, priority, dropped) in steps {
        #expect(q.push(item, priority) == dropped, "\(item)")
    }
    var left: [String] = []
    while let item = q.popFirst() { left.append(item) }
    #expect(left == ["stop", "stop it"])
}
