import Foundation

// Live view (plan V1): while a Claude agent task runs, a capture stream fills a ring buffer with frames of the display
// the task works on, and each turn takes the freshest one. This file is the pure part: the buffer, the withholding
// rule for every frame, and when a stream may run. Frames exist only in memory; nothing here writes or logs them.

/// One captured frame. `Pixels` is the Mac side's copied pixel planes, or a fake in tests.
public struct LiveFrame<Pixels: Sendable>: Sendable {
    /// The display it shows (`CGDirectDisplayID`).
    public let display: UInt32
    /// When it was captured, in seconds on the host clock (the clock the guard samples use too).
    public let at: Double
    public let width: Int
    public let height: Int
    /// What the frame costs in memory, for the capacity statement and the cost line.
    public let bytes: Int
    public let pixels: Pixels

    public init(display: UInt32, at: Double, width: Int, height: Int, bytes: Int, pixels: Pixels) {
        self.display = display; self.at = at; self.width = width; self.height = height; self.bytes = bytes; self.pixels = pixels
    }
}

/// The two withholding conditions, read at one time: secure input (a password prompt anywhere has the keyboard) and
/// a focused password field. The same rule `ConversationPicture.withheld` applies to a turn's picture.
public struct FrameGuardSample: Sendable, Equatable {
    public let at: Double
    public let secureInput: Bool
    public let passwordFocus: Bool

    public init(at: Double, secureInput: Bool, passwordFocus: Bool) {
        self.at = at; self.secureInput = secureInput; self.passwordFocus = passwordFocus
    }

    /// Why frames are withheld now, or nil.
    public var reason: String? {
        if secureInput { return ConversationPicture.secureInput }
        if passwordFocus { return ConversationPicture.passwordField }
        return nil
    }
}

/// What became of a frame offered to the buffer.
public enum FrameOffer: Equatable, Sendable {
    case stored
    /// Withholding is on, or the frame was taken before the clear sample that ended it.
    case withheld
    /// No clear guard sample covers the frame's time (none yet, or the sampler fell behind): dropped, fail closed.
    case unguarded
    /// Older than the newest stored frame.
    case outOfOrder
}

/// The frames of one task, oldest first, at most `capacity`; the oldest is evicted first. A frame is stored only when
/// a clear guard sample was taken at or before its capture time, no withholding sample came after that one, and the
/// newest clear sample is at most `guardMaxAge` older than the frame. When withholding begins the whole buffer is
/// cleared: a password dialog fading in can be in the frames taken between the last clear sample and this one, and
/// which of them is unknowable. The buffer owns its frames; callers get values, and `clear()` drops every one.
public struct FrameRing<Pixels: Sendable>: Sendable {
    /// 2 s at 10 frames a second. At the capture size (1288 px on the long side, 4:2:0 pixels, 1.5 bytes a pixel) a
    /// 16:10 frame is 1.56 MB, so a full buffer is about 31 MB.
    public static var defaultCapacity: Int { 20 }
    /// How old the newest clear sample may be when a frame arrives (the sampler runs at the frame rate, 0.1 s).
    public static var guardMaxAge: Double { 0.3 }

    public let capacity: Int
    public private(set) var frames: [LiveFrame<Pixels>] = []
    /// The time of the first clear sample since withholding last ended (nil: withheld, or no sample yet).
    private var clearSince: Double?
    private var lastClear = -Double.infinity
    /// Why frames are withheld now, or nil.
    public private(set) var withheldReason: String?
    /// The earlier moments for the next turn (plan V3): fed with each stored frame that comes with a thumbnail, and
    /// cleared with the buffer, so withholding and the end of the task drop them too.
    public private(set) var keyframes = KeyframeSet<Pixels>()

    public init(capacity: Int = FrameRing.defaultCapacity) { self.capacity = max(1, capacity) }

    public var isEmpty: Bool { frames.isEmpty }
    public var count: Int { frames.count }
    /// The buffer's frames plus the keyframes it no longer holds (a frame in both shares its pixels).
    public var bytes: Int { frames.reduce(0) { $0 + $1.bytes } + keyframes.bytes }

    /// Takes a guard sample. True when it cleared frames from the buffer.
    @discardableResult
    public mutating func observe(_ sample: FrameGuardSample) -> Bool {
        if let why = sample.reason {
            withheldReason = why
            clearSince = nil
            let had = !frames.isEmpty || keyframes.count > 0
            frames.removeAll()
            keyframes.clear()
            return had
        }
        withheldReason = nil
        if clearSince == nil { clearSince = sample.at }
        lastClear = max(lastClear, sample.at)
        return false
    }

    /// `thumb`, the frame's luma thumbnail, feeds the keyframe set when the frame is stored.
    public mutating func offer(_ frame: LiveFrame<Pixels>, thumb: LumaThumb? = nil) -> FrameOffer {
        guard withheldReason == nil else { return .withheld }
        guard let since = clearSince else { return .unguarded }
        if frame.at < since { return .withheld }
        if frame.at - lastClear > Self.guardMaxAge { return .unguarded }
        if let last = frames.last, frame.at < last.at { return .outOfOrder }
        frames.append(frame)
        if frames.count > capacity { frames.removeFirst(frames.count - capacity) }
        if let thumb { keyframes.offer(frame, thumb: thumb) }
        return .stored
    }

    /// Drops every frame and forgets the guard state: the next frame needs a fresh clear sample.
    public mutating func clear() {
        frames.removeAll()
        keyframes.clear()
        clearSince = nil
        lastClear = -.infinity
        withheldReason = nil
    }

    /// The earlier moments for the turn being built (`KeyframeSet.take`); the newest frame becomes the next reference.
    public mutating func takeKeyframes() -> [KeyframeChoice<Pixels>] { keyframes.take() }

    /// The newest frame of `display` (any display when nil).
    public func freshest(display: UInt32? = nil) -> LiveFrame<Pixels>? {
        frames.last { display == nil || $0.display == display }
    }

    /// The frames taken after `time`, oldest first, of `display` (any display when nil).
    public func frames(since time: Double, display: UInt32? = nil) -> [LiveFrame<Pixels>] {
        frames.filter { $0.at > time && (display == nil || $0.display == display) }
    }
}

/// When a live-view stream runs (plan V1): only for a task of the agent harness (`agentHarness` `agent`, plan A1) on
/// the Claude backend with task screenshots on. Never on the local backend, for a grammar command or while idle.
public enum LiveViewPolicy {
    public static let framesPerSecond = 10
    /// The capture's long side in pixels: 46 tiles of 28 px, about the 1280 px the agent's turn frame is sent at.
    public static let captureLongSide = 1288

    public static func runs(backend: EffectiveBackend, agentHarness: Bool, taskScreenshots: Bool) -> Bool {
        backend == .claude && agentHarness && taskScreenshots
    }
}

/// What a stream cost, for one log line when it stops and for `nohands-cli live-capture`. Counts only, no pixels.
public struct LiveCaptureStats: Sendable, Equatable {
    public var offered = 0
    public var stored = 0
    public var withheld = 0
    public var unguarded = 0
    /// Times withholding began and cleared frames from the buffer.
    public var cleared = 0
    /// CPU time spent copying frames out of the stream, in nanoseconds.
    public var copyNs: UInt64 = 0
    public var peakBytes = 0

    public init() {}

    public mutating func count(_ offer: FrameOffer) {
        offered += 1
        switch offer {
        case .stored: stored += 1
        case .withheld: withheld += 1
        case .unguarded, .outOfOrder: unguarded += 1
        }
    }

    /// `seconds` the stream ran; `cpuPercent` the whole app's CPU over that time (one core is 100).
    public func line(seconds: Double, cpuPercent: Double) -> String {
        let fps = seconds > 0 ? Double(offered) / seconds : 0
        let copyMs = offered > 0 ? Double(copyNs) / Double(offered) / 1_000_000 : 0
        return String(format: "live view: %.1f s, %d frames (%.1f a second), %d kept, %d withheld, %d unguarded, %d clears, copy %.2f ms a frame, buffer peak %.1f MB, app CPU %.1f%%",
                      seconds, offered, fps, stored, withheld, unguarded, cleared, copyMs, Double(peakBytes) / 1_048_576, cpuPercent)
    }
}
