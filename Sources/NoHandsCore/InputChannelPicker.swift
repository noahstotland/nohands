import Foundation

/// Picks which channel of a multichannel microphone to listen on: the loudest one, with hysteresis. It starts on
/// channel 0 and moves only after another channel has been `ratio` times louder (2 = +6 dB) for `hold` seconds in a
/// row, so a stereo mic with the voice on both sides does not flap. Levels are linear RMS; near-silence never moves it.
public struct InputChannelPicker: Sendable, Equatable {
    public private(set) var channel = 0
    private var challenger = -1
    private var heldFor: TimeInterval = 0
    public let ratio: Float
    public let hold: TimeInterval
    /// Below this RMS (about -60 dBFS) a channel counts as silent.
    public let floor: Float

    public init(ratio: Float = 2, hold: TimeInterval = 1, floor: Float = 0.001) {
        self.ratio = ratio
        self.hold = hold
        self.floor = floor
    }

    /// Feeds one buffer's per-channel levels, `duration` seconds long; returns the channel to listen on.
    public mutating func update(levels: [Float], duration: TimeInterval) -> Int {
        if channel >= levels.count { channel = 0 }
        guard let loudest = levels.indices.max(by: { levels[$0] < levels[$1] }),
              loudest != channel, levels[loudest] >= max(levels[channel], floor) * ratio
        else { challenger = -1; heldFor = 0; return channel }
        if challenger == loudest { heldFor += duration } else { challenger = loudest; heldFor = duration }
        if heldFor >= hold { channel = loudest; challenger = -1; heldFor = 0 }
        return channel
    }
}
