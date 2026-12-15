import Foundation

/// Measures how long the audio has been quiet at its end, in 16 ms frames, finer than the VAD's 256 ms chunks.
/// Quiet is below `max(3 × floor, 0.002)` RMS, where the floor is the quietest frame of the last 1.5 s. When that
/// threshold is above a quarter of the loudest frame since the last reset, the noise is too close to the speech to
/// tell a pause from a soft sound: `usable` is false and the VAD's own waits decide.
public struct PauseTracker: Sendable {
    public static let frameSamples = 256          // 16 ms at 16 kHz
    static let frameMs = 16
    static let floorFrames = 94                   // about 1.5 s
    static let minThreshold: Float = 0.002

    private var recent: [Float] = []              // RMS of the last `floorFrames` frames
    private var carry: [Float] = []               // samples short of a whole frame
    private var peak: Float = 0
    private var quietFrames = 0

    public init() {}

    /// Feed the next samples (any length).
    public mutating func feed(_ samples: [Float]) {
        carry += samples
        var start = 0
        while carry.count - start >= Self.frameSamples {
            var sum: Float = 0
            for v in carry[start..<start + Self.frameSamples] { sum += v * v }
            frame((sum / Float(Self.frameSamples)).squareRoot())
            start += Self.frameSamples
        }
        carry.removeFirst(start)
    }

    private mutating func frame(_ rms: Float) {
        recent.append(rms)
        if recent.count > Self.floorFrames { recent.removeFirst(recent.count - Self.floorFrames) }
        peak = max(peak, rms)
        quietFrames = rms < threshold ? quietFrames + 1 : 0
    }

    private var threshold: Float { max(3 * (recent.min() ?? 0), Self.minThreshold) }

    /// The quiet run at the end of the audio so far, in ms.
    public var trailingQuietMs: Int { quietFrames * Self.frameMs }

    /// False when the noise floor is too close to the speech peak to trust `trailingQuietMs`.
    public var usable: Bool { threshold <= peak / 4 }

    /// Start a new utterance: forget the peak and the quiet run; the floor keeps tracking the room.
    public mutating func reset() {
        peak = 0
        quietFrames = 0
    }
}
