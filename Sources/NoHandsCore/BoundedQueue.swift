import Foundation

/// A queue with a drop policy that never drops a stop and says what it dropped.
/// `keep` (a stop) is never dropped; `normal` is dropped oldest first when the queue is over capacity, after any
/// `latest`; `latest` (a partial transcript) replaces the queued one, silently. With only `keep` items queued the
/// queue grows past capacity rather than drop one, up to `hardLimit` if set; past it the oldest `keep` goes too.
public struct BoundedQueue<Element: Sendable>: Sendable {
    public enum Priority: Sendable { case keep, normal, latest }

    public let capacity: Int
    public let hardLimit: Int?
    private var items: [(element: Element, priority: Priority)] = []

    public init(capacity: Int, hardLimit: Int? = nil) {
        let capacity = max(1, capacity)
        self.capacity = capacity
        self.hardLimit = hardLimit.map { max(capacity, $0) }
    }

    public var count: Int { items.count }

    /// Adds `element` and returns the items it pushed out, oldest first: `normal` ones, and `keep` ones past
    /// `hardLimit`. A replaced `latest` is not returned.
    public mutating func push(_ element: Element, _ priority: Priority) -> [Element] {
        if priority == .latest { items.removeAll { $0.priority == .latest } }
        items.append((element, priority))
        var dropped: [Element] = []
        while items.count > capacity {
            if let i = items.firstIndex(where: { $0.priority == .latest }) {
                items.remove(at: i)
            } else if let i = items.firstIndex(where: { $0.priority == .normal }) {
                dropped.append(items.remove(at: i).element)
            } else {
                break
            }
        }
        if let hardLimit { while items.count > hardLimit { dropped.append(items.removeFirst().element) } }
        return dropped
    }

    public mutating func popFirst() -> Element? {
        items.isEmpty ? nil : items.removeFirst().element
    }
}
