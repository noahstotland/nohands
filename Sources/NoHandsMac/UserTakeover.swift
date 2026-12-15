import Foundation
import CoreGraphics
import NoHandsCore

/// Reads how long ago the user last used the keyboard, a mouse button or the scroll wheel, and where the pointer is.
/// Ages only: never which key, never any content.
public protocol HardwareInputReading: Sendable {
    /// Seconds since the last hardware event of `kind`.
    func secondsSince(_ kind: InputKind) -> Double
    func pointer() -> CGPoint?
    /// The clock `OwnInput` is stamped with: seconds of system uptime.
    func now() -> Double
}

/// The system's own per-type idle clocks for the hardware (HID) state. Polling them is not an event tap: nothing is
/// intercepted, and no app's input is read.
public struct HIDInputReader: HardwareInputReading {
    public init() {}

    static let types: [InputKind: [CGEventType]] = [
        .key: [.keyDown, .flagsChanged],
        .button: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
        .scroll: [.scrollWheel],
    ]

    public func secondsSince(_ kind: InputKind) -> Double {
        (Self.types[kind] ?? []).map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
    }

    public func pointer() -> CGPoint? { CGEvent(source: nil)?.location }
    public func now() -> Double { ProcessInfo.processInfo.systemUptime }
}

/// Polls the reader while a task runs and asks `UserTakeover.detect` whether the user took over.
@MainActor public final class UserTakeoverWatch {
    public static let interval: Duration = .milliseconds(50)

    private let reader: any HardwareInputReading
    private let own: () -> OwnInput
    private let interval: Duration
    private var task: Task<Void, Never>?
    private var reason: TakeoverReason?

    public init(reader: any HardwareInputReading, own: @escaping () -> OwnInput, interval: Duration = UserTakeoverWatch.interval) {
        self.reader = reader
        self.own = own
        self.interval = interval
    }

    /// Starts polling; the first takeover calls `onTakeover` once and ends the poll.
    public func start(onTakeover: @escaping @MainActor () -> Void) {
        let start = TakeoverStart(at: reader.now(), pointer: reader.pointer())
        let interval = self.interval
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                let r = self.reader
                let ages = Dictionary(uniqueKeysWithValues: InputKind.allCases.map { ($0, r.secondsSince($0)) })
                let sample = TakeoverSample(now: r.now(), ages: ages, pointer: r.pointer())
                if let reason = UserTakeover.detect(sample, own: self.own(), start: start) {
                    self.reason = reason
                    onTakeover()
                    return
                }
            }
        }
    }

    /// Stops polling and says what took over, if anything did.
    public func finish() -> TakeoverReason? {
        task?.cancel()
        task = nil
        return reason
    }
}
