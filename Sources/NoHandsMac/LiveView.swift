import Foundation
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreImage
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import os
import NoHandsCore

// Live view (plan V1): a ScreenCaptureKit stream of one display into an in-memory ring buffer while a Claude agent
// task runs. The pure rules (the buffer, withholding, when it runs) are `FrameRing` and `LiveViewPolicy` in
// NoHandsCore; this file is the thin capture. Frames are never written to disk and never logged.

/// A frame's pixels as the stream delivers them: 4:2:0 full range, the luma plane then the interleaved chroma plane,
/// rows packed. Copied out of the sample buffer on the stream's queue, so nothing of ScreenCaptureKit crosses a thread.
public struct LivePixels: Sendable {
    public let luma: Data
    public let chroma: Data
    public init(luma: Data, chroma: Data) { self.luma = luma; self.chroma = chroma }
}

public typealias LiveViewFrame = LiveFrame<LivePixels>

/// Seconds on the host clock (`mach_absolute_time`), the clock ScreenCaptureKit stamps frames with.
enum HostClock {
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(info.denom))
    }()

    static func seconds(machTime: UInt64) -> Double {
        Double(machTime) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }

    static func now() -> Double { seconds(machTime: mach_absolute_time()) }
}

/// Owns the frames of the running task. Open between `open()` and `close()`; a frame offered while closed (one the
/// stream delivers after the task ended) is dropped. Callers get values; `close()` drops every frame the buffer holds.
public final class LiveFrameStore<Pixels: Sendable>: Sendable {
    private struct State: Sendable {
        var ring: FrameRing<Pixels>
        var stats = LiveCaptureStats()
        var isOpen = false
    }
    private let state: OSAllocatedUnfairLock<State>

    public init(capacity: Int = FrameRing<Pixels>.defaultCapacity) {
        state = OSAllocatedUnfairLock(initialState: State(ring: FrameRing(capacity: capacity)))
    }

    public func open() {
        state.withLock { $0 = State(ring: FrameRing(capacity: $0.ring.capacity), isOpen: true) }
    }

    /// Drops every frame and stops taking new ones. Returns what the stream cost.
    @discardableResult
    public func close() -> LiveCaptureStats {
        state.withLock { s in
            s.ring.clear()
            s.isOpen = false
            return s.stats
        }
    }

    public func observe(_ sample: FrameGuardSample) {
        state.withLock { s in
            guard s.isOpen else { return }
            if s.ring.observe(sample) { s.stats.cleared += 1 }
        }
    }

    @discardableResult
    public func offer(_ frame: LiveFrame<Pixels>, thumb: LumaThumb? = nil, copyNs: UInt64 = 0) -> FrameOffer? {
        state.withLock { s in
            guard s.isOpen else { return nil }
            let offer = s.ring.offer(frame, thumb: thumb)
            s.stats.count(offer)
            s.stats.copyNs += copyNs
            s.stats.peakBytes = max(s.stats.peakBytes, s.ring.bytes)
            return offer
        }
    }

    /// The newest frame of `display` (any when nil): the turn's frame (V2) and the keyframe search (V3) start here.
    public func freshest(display: UInt32? = nil) -> LiveFrame<Pixels>? { state.withLock { $0.ring.freshest(display: display) } }

    /// The earlier moments for the turn being built (plan V3), oldest first; the newest frame becomes the next
    /// turn's reference. Empty while closed.
    public func takeKeyframes() -> [KeyframeChoice<Pixels>] { state.withLock { $0.isOpen ? $0.ring.takeKeyframes() : [] } }

    /// The newest frame's thumbnail and the tiles that keep changing, for the action check (plan V4); nil while
    /// closed or before the first frame.
    public func latestThumb() -> (thumb: LumaThumb, busy: [Bool])? {
        state.withLock { s in
            guard s.isOpen, let t = s.ring.keyframes.latest else { return nil }
            return (t, s.ring.keyframes.busy)
        }
    }

    /// The frames taken after `time` (host-clock seconds), oldest first.
    public func frames(since time: Double, display: UInt32? = nil) -> [LiveFrame<Pixels>] {
        state.withLock { $0.ring.frames(since: time, display: display) }
    }

    public var isEmpty: Bool { state.withLock { $0.ring.isEmpty } }
    public var isOpen: Bool { state.withLock { $0.isOpen } }
}

/// What `TaskRunner` starts and stops. `stop()` is synchronous: the buffer is empty when it returns.
@MainActor public protocol LiveFrameCapturing: AnyObject {
    var store: LiveFrameStore<LivePixels> { get }
    var isRunning: Bool { get }
    /// The display being captured while running.
    var display: UInt32? { get }
    /// Starts capturing `display` (the main display when nil or gone). False when it could not start (no Screen
    /// Recording grant, no display, ScreenCaptureKit refused); the task goes on without live frames.
    func start(display: UInt32?) async -> Bool
    func stop()
}

/// The ScreenCaptureKit stream plus the guard sampler.
@MainActor public final class LiveCapture: LiveFrameCapturing {
    public let store = LiveFrameStore<LivePixels>()
    private let stream = LiveStream()
    private var sampler: Task<Void, Never>?
    /// Bumped by every start and stop, so a start that finishes after a stop stops its stream again.
    private var generation = 0
    private var began: (wall: Double, cpu: Double)?
    public private(set) var isRunning = false
    public private(set) var display: UInt32?
    /// Called with the cost line when a stream stops (the CLI prints it; the app logs it).
    public var onStop: ((String) -> Void)?

    public init() {}

    /// Starting again on another display moves the stream there (the buffer starts empty).
    public func start(display: UInt32?) async -> Bool {
        if isRunning {
            if display == nil || display == self.display { return true }
            stop()
        }
        // Preflight never prompts; only the menu item asks for the grant.
        guard Permissions.screenRecordingGranted() else { return false }
        generation += 1
        let gen = generation
        isRunning = true
        store.open()
        began = (HostClock.now(), Self.cpuSeconds())
        let store = self.store
        sampler = Task.detached(priority: .userInitiated) {
            while !Task.isCancelled {
                store.observe(GuardProbe.sample())
                try? await Task.sleep(for: .milliseconds(1000 / LiveViewPolicy.framesPerSecond))
            }
        }
        let started = await stream.start(display: display, store: store)
        if gen != generation {   // stopped while starting
            await stream.stop()
            return false
        }
        guard let started else {
            stop()
            return false
        }
        self.display = started
        return true
    }

    public func stop() {
        guard isRunning else { return }
        generation += 1
        isRunning = false
        display = nil
        sampler?.cancel()
        sampler = nil
        let stats = store.close()
        let stream = self.stream
        Task { await stream.stop() }
        if let began {
            let wall = HostClock.now() - began.wall
            let cpu = wall > 0 ? (Self.cpuSeconds() - began.cpu) / wall * 100 : 0
            let line = stats.line(seconds: wall, cpuPercent: cpu)
            PipelineLog.info(line)
            onStop?(line)
        }
        began = nil
    }

    /// The display holding the centre of `rect` (global coordinates, top-left origin, as AX reports a window).
    public static func display(containing rect: CGRect?) -> UInt32? {
        guard let rect else { return nil }
        var id: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(CGPoint(x: rect.midX, y: rect.midY), 1, &id, &count) == .success, count > 0 else { return nil }
        return id
    }

    /// User plus system CPU time of the whole app, in seconds.
    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return s(usage.ru_utime) + s(usage.ru_stime)
    }
}

/// The withholding conditions, read now: secure input, and whether the system-wide focused element is a password field.
enum GuardProbe {
    static func sample() -> FrameGuardSample {
        let secure = IsSecureEventInputEnabled()
        var password = false
        if !secure, let focused = AXQuery.element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute, timeout: 0.05) {
            let role = AXQuery.string(focused, kAXRoleAttribute), subrole = AXQuery.string(focused, kAXSubroleAttribute)
            password = role == "AXSecureTextField" || subrole == "AXSecureTextField"
        }
        // Stamped after the reads: a clear sample vouches only for frames taken from then on.
        return FrameGuardSample(at: HostClock.now(), secureInput: secure, passwordFocus: password)
    }
}

/// Owns the `SCStream`; every ScreenCaptureKit value stays inside this actor or the sink's queue.
actor LiveStream {
    private var stream: SCStream?
    private var sink: FrameSink?

    /// The display it captures, or nil when it could not start.
    func start(display wanted: UInt32?, store: LiveFrameStore<LivePixels>) async -> UInt32? {
        if stream != nil { await stop() }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let main = CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == wanted })
                    ?? content.displays.first(where: { $0.displayID == main }) ?? content.displays.first else { return nil }
            // NoHands' own windows (HUD, badges, draft card) are left out of the frames.
            let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            let size = ScreenshotGeometry.imageSize(window: CGSize(width: display.width, height: display.height),
                                                    backingScale: CGFloat(filter.pointPixelScale),
                                                    maxSide: CGFloat(LiveViewPolicy.captureLongSide))
            let config = SCStreamConfiguration()
            config.width = Int(size.width)
            config.height = Int(size.height)
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(LiveViewPolicy.framesPerSecond))
            config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            config.queueDepth = 3
            config.showsCursor = false
            config.capturesAudio = false
            let sink = FrameSink(store: store, display: display.displayID)
            let stream = SCStream(filter: filter, configuration: config, delegate: sink)
            try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                stream.startCapture { error in if let error { c.resume(throwing: error) } else { c.resume() } }
            }
            self.stream = stream
            self.sink = sink
            return display.displayID
        } catch {
            PipelineLog.warning("live view: capture did not start", detail: error.localizedDescription)
            return nil
        }
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        sink = nil
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            stream.stopCapture { _ in c.resume() }
        }
    }
}

/// Receives the stream's frames on its own queue and copies each into a `LivePixels` value for the store.
final class FrameSink: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    let store: LiveFrameStore<LivePixels>
    let display: UInt32
    let queue = DispatchQueue(label: "nohands.live-view", qos: .userInitiated)

    init(store: LiveFrameStore<LivePixels>, display: UInt32) {
        self.store = store
        self.display = display
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        guard let frame = Self.copy(sampleBuffer, display: display) else { return }
        // The keyframe set (plan V3) and the action check (plan V4) compare frames by this thumbnail.
        let thumb = LumaThumb(width: frame.width, height: frame.height, luma: frame.pixels.luma)
        store.offer(frame, thumb: thumb, copyNs: clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        PipelineLog.warning("live view: stream stopped", detail: error.localizedDescription)
    }

    /// A complete frame's planes, rows packed; nil for an idle frame (nothing changed) or an unexpected format.
    static func copy(_ sampleBuffer: CMSampleBuffer, display: UInt32) -> LiveViewFrame? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer),
              CVPixelBufferGetPlaneCount(pixels) == 2 else { return nil }
        let at = (info[.displayTime] as? UInt64).map { HostClock.seconds(machTime: $0) } ?? HostClock.now()
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        func plane(_ i: Int, bytesPerPixel: Int) -> Data? {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pixels, i) else { return nil }
            let rowBytes = CVPixelBufferGetWidthOfPlane(pixels, i) * bytesPerPixel
            let rows = CVPixelBufferGetHeightOfPlane(pixels, i)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, i)
            var out = Data(count: rowBytes * rows)
            out.withUnsafeMutableBytes { dst in
                guard let d = dst.baseAddress else { return }
                for r in 0..<rows { memcpy(d + r * rowBytes, base + r * stride, rowBytes) }
            }
            return out
        }
        guard let luma = plane(0, bytesPerPixel: 1), let chroma = plane(1, bytesPerPixel: 2) else { return nil }
        return LiveViewFrame(display: display, at: at, width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels),
                             bytes: luma.count + chroma.count, pixels: LivePixels(luma: luma, chroma: chroma))
    }
}

/// A live frame as the turn's JPEG (V2): pixels back into a pixel buffer, converted to RGB, badges drawn, encoded in
/// memory. Nothing is written or logged.
enum LiveFrameEncoder {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func image(_ frame: LiveViewFrame) -> CGImage? {
        var made: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(nil, frame.width, frame.height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attrs, &made) == kCVReturnSuccess,
              let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        func fill(_ i: Int, _ data: Data, bytesPerPixel: Int) -> Bool {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, i) else { return false }
            let rowBytes = CVPixelBufferGetWidthOfPlane(buffer, i) * bytesPerPixel
            let rows = CVPixelBufferGetHeightOfPlane(buffer, i), stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, i)
            guard data.count >= rowBytes * rows else { return false }
            data.withUnsafeBytes { src in
                guard let s = src.baseAddress else { return }
                for r in 0..<rows { memcpy(base + r * stride, s + r * rowBytes, rowBytes) }
            }
            return true
        }
        let ok = fill(0, frame.pixels.luma, bytesPerPixel: 1) && fill(1, frame.pixels.chroma, bytesPerPixel: 2)
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard ok else { return nil }
        let ci = CIImage(cvPixelBuffer: buffer)
        return context.createCGImage(ci, from: ci.extent)
    }

    static func shot(_ frame: LiveViewFrame, display: DisplaySpace, badges: [Int: UIElementInfo], app: String) -> StepScreenshot? {
        guard let image = image(frame) else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        let blank = TurnFrame.shot(jpeg: Data(), imageSize: size, display: display, app: app)
        guard let jpeg = WindowScreenshotter.encode(image, badges: badges, shot: blank) else { return nil }
        return TurnFrame.shot(jpeg: jpeg, imageSize: size, display: display, app: app)
    }

    /// An earlier moment (plan V3): the changed part of a frame, no badges (its numbers would not be the current
    /// list's), encoded in memory.
    static func moment(_ choice: KeyframeChoice<LivePixels>, current: LiveViewFrame) -> EarlierMoment? {
        guard let image = image(choice.frame)?.cropping(to: choice.crop) else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        let blank = StepScreenshot(jpeg: Data(), imageSize: size, windowFrame: CGRect(origin: .zero, size: size), app: "")
        guard let jpeg = WindowScreenshotter.encode(image, badges: [:], shot: blank) else { return nil }
        return EarlierMoment(jpeg: jpeg, size: size, region: choice.crop, secondsBefore: max(0, current.at - choice.frame.at))
    }

    /// The displays as the turn frame maps them, from `NSScreen` (the first is the main display).
    @MainActor static func displays() -> [DisplaySpace] {
        let screens = NSScreen.screens
        guard let main = screens.first else { return [] }
        return screens.compactMap { screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { return nil }
            return DisplaySpace(id: id, appKitFrame: screen.frame, mainHeight: main.frame.height, scale: screen.backingScaleFactor)
        }
    }
}
