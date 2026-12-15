import Testing
@testable import NoHandsCore

/// `ms` of a signal whose RMS is `level` (alternating signs).
private func tone(_ level: Float, ms: Int) -> [Float] { (0..<(ms * 16)).map { $0 % 2 == 0 ? level : -level } }

@Test func pauseTrackerMeasuresTheQuietRunAndTurnsOffInNoise() {
    // (audio, trailing quiet in ms, usable)
    let table: [(String, [Float], Int, Bool)] = [
        ("silence, speech, 288 ms of silence", tone(0, ms: 512) + tone(0.2, ms: 512) + tone(0, ms: 288), 288, true),
        ("still speaking", tone(0, ms: 512) + tone(0.2, ms: 512), 0, true),
        ("soft room, speech, 256 ms of room", tone(0.004, ms: 512) + tone(0.2, ms: 512) + tone(0.004, ms: 256), 256, true),
        ("loud room: noise too close to the speech", tone(0.06, ms: 512) + tone(0.2, ms: 512) + tone(0.06, ms: 288), 288, false),
        ("no speech yet", tone(0, ms: 512), 512, false),
    ]
    for (name, audio, quiet, usable) in table {
        var t = PauseTracker()
        for start in stride(from: 0, to: audio.count, by: 1024) { t.feed(Array(audio[start..<min(start + 1024, audio.count)])) }
        #expect(t.trailingQuietMs == quiet && t.usable == usable, "\(name): \(t.trailingQuietMs) ms, usable \(t.usable)")
    }
}
