import Testing
@testable import NoHandsCore

/// Each case feeds buffers of 0.25 s and checks the channel after the last one.
@Test(arguments: [
    // Mono stays on 0.
    ([[Float]](repeating: [0.2], count: 8), 0),
    // Voice only on channel 2: moves after a second (4 buffers), not before.
    ([[Float]](repeating: [0, 0, 0.2], count: 3), 0),
    ([[Float]](repeating: [0, 0, 0.2], count: 4), 2),
    // Similar level on both sides of a stereo mic (+3 dB): never moves.
    ([[Float]](repeating: [0.1, 0.14], count: 20), 0),
    // Louder for less than the hold, interrupted, then louder again: the hold restarts.
    ([[0.01, 0.2], [0.01, 0.2], [0.01, 0.2], [0.2, 0.2], [0.01, 0.2], [0.01, 0.2]], 0),
    // Near-silence everywhere never moves it, even if one channel is relatively louder.
    ([[Float]](repeating: [0, 0.0009], count: 8), 0),
    // Once moved, it holds the new channel until channel 0 is clearly louder again for a second.
    ([[Float]](repeating: [0, 0.2], count: 4) + [[Float]](repeating: [0.25, 0.2], count: 8), 1),
    ([[Float]](repeating: [0, 0.2], count: 4) + [[Float]](repeating: [0.5, 0.2], count: 4), 0),
    // The device loses channels: falls back to 0.
    ([[Float]](repeating: [0, 0, 0.2], count: 4) + [[0.2]], 0),
] as [([[Float]], Int)])
func inputChannelPickerFollowsTheClearlyLouderChannel(buffers: [[Float]], expected: Int) {
    var picker = InputChannelPicker()
    var channel = -1
    for levels in buffers { channel = picker.update(levels: levels, duration: 0.25) }
    #expect(channel == expected)
}
