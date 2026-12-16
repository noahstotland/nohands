import Testing
import NoHandsCore
@testable import NoHandsMac

/// Says the turn ended once it has heard `endAfter` samples since its last reset; records what it was fed.
private actor FakeDetector: EndOfTurnDetecting {
    let endAfter: Int
    var heard = 0
    var feeds: [Int] = []
    var resets = 0
    init(endAfter: Int) { self.endAfter = endAfter }
    func feed(_ samples: [Float]) async -> Bool {
        feeds.append(samples.count)
        heard += samples.count
        return heard >= endAfter
    }
    func reset() async { heard = 0; resets += 1 }
}

/// Ends at once, except a feed of 7 samples, which runs until the test lets it finish, and one of 16 samples (1 ms of
/// audio), which takes 40 ms of the test's clock. Counts resets.
private actor SlowDetector: EndOfTurnDetecting {
    let clock: ManualClock
    let late = TestGate()
    var resets = 0
    init(clock: ManualClock) { self.clock = clock }
    func feed(_ samples: [Float]) async -> Bool {
        if samples.count == 7 { await late.wait() }
        if samples.count == 16 { clock.advance(.milliseconds(40)) }
        return true
    }
    func reset() async { resets += 1 }
}

/// Waits (a bounded number of turns) until `ready` holds.
private func until(_ ready: () async -> Bool) async {
    for _ in 0..<5000 where !(await ready()) { try? await Task.sleep(for: .milliseconds(1)) }
}

@Test func aSlowModelCallNeverHoldsUpTheAudioLoop() async throws {
    // Every wait is on the test's clock: the 200 ms limit passes when the test says so, never because the machine is busy.
    let clock = ManualClock()
    let slow = SlowDetector(clock: clock)
    let bounded = BoundedDetector(slow, limitMs: 200, now: { clock.now() }, sleep: { try await clock.sleep($0) })
    let piece = [Float](repeating: 0, count: 3200)
    #expect(await bounded.feed(piece))                        // in time: its answer
    async let late = bounded.feed([Float](repeating: 0, count: 7))
    await until { clock.sleeping == 1 }                       // the late call's limit is running
    clock.advance(.milliseconds(200))
    #expect(await late == false)                              // late: "not ended", at the limit, the call still running
    await bounded.reset()                                     // the late call is still running: this utterance too
    #expect(await bounded.feed(piece) == false)
    slow.late.open()                                          // the late call ends; the reset queued behind it runs
    await until { await slow.resets == 1 }
    #expect(await bounded.feed(piece) == false)               // the utterance missed audio: sits it out
    await bounded.reset()
    #expect(await bounded.feed(piece))                        // the next utterance has the model again
    // Each call in time but slower than the audio it hears: sits out once the waits pass the audio plus the limit.
    await bounded.reset()
    var answers: [Bool] = []
    for _ in 0..<12 { answers.append(await bounded.feed([Float](repeating: 0, count: 16))) }
    #expect(answers.first == true && answers.last == false, "\(answers)")
}

private func job(_ kind: VoicePipeline.ASRJob.Kind, _ id: Int, _ samples: Int, voicedEnd: Int? = nil) -> VoicePipeline.ASRJob {
    VoicePipeline.ASRJob(kind: kind, segment: UtteranceSegment(id: id, samples: [Float](repeating: 0.1, count: samples),
                                                               voicedEnd: voicedEnd ?? samples), at: .now)
}

@Test func theFeedHearsEachUtteranceOnceTagsPauseAndEarlyPassesAndAddsOnePassWhenTheEndComesLater() async {
    let detector = FakeDetector(endAfter: 1600)
    var feed = EndOfTurnFeed(detector: detector, silenceMs: 2000)
    let piece = [Float](repeating: 0, count: 100)
    // (jobs one piece produced, what comes out: kind, samples, tagged as the end of the turn)
    let table: [([VoicePipeline.ASRJob], [(VoicePipeline.ASRJob.Kind, Int, Bool)])] = [
        ([job(.partial, 1, 1000)], [(.partial, 1000, false)]),          // the utterance so far: 1000 heard
        ([job(.pause, 1, 1100)], [(.pause, 1100, false)]),              // 1100: not yet
        ([job(.early, 1, 1024)], [(.early, 1024, false)]),              // 1200
        ([], []), ([], []), ([], []),                                   // 1300 .. 1500: still quiet, no end
        ([], [(.pause, 1600, true)]),                                   // the end, after both passes: one added pass over the pause pass and the five pieces since
        ([], []),                                                       // offered once only
        ([job(.full, 1, 2000)], [(.full, 2000, false)]),                // closed: reset, nothing fed
        ([job(.pause, 2, 1700)], [(.pause, 1700, true)]),               // a new utterance, heard whole: tagged
        ([], []),
    ]
    for (n, (jobs, want)) in table.enumerated() {
        let out = await feed.step(jobs, piece: piece)
        #expect(out.map { "\($0.kind) \($0.segment.samples.count) \($0.endOfTurn)" } == want.map { "\($0.0) \($0.1) \($0.2)" }, "step \(n)")
    }
    #expect(await detector.feeds == [1000, 100, 100, 100, 100, 100, 100, 100, 1700, 100])
    #expect(await detector.resets == 2)   // each utterance starts from a reset
    // An end heard too close to the full silence adds no pass: the full pass is about to decide. Partials that keep
    // coming through the quiet (no new voice) do not restart the count.
    for (silenceMs, partials, added) in [(510, false, false), (520, false, true), (510, true, false)] {   // limit 160 or 320 samples
        var late = EndOfTurnFeed(detector: FakeDetector(endAfter: 1300), silenceMs: silenceMs)
        let quiet: [[VoicePipeline.ASRJob]] = partials ? [[job(.partial, 4, 1100, voicedEnd: 1000)], [job(.partial, 4, 1200, voicedEnd: 1000)]] : [[], []]
        for jobs in [[job(.pause, 4, 1000)]] + quiet { _ = await late.step(jobs, piece: piece) }
        let last = partials ? [job(.partial, 4, 1300, voicedEnd: 1000)] : []
        let out = await late.step(last, piece: piece)   // the end, 300 samples after the pause pass
        #expect(out.contains { $0.endOfTurn } == added, "\(silenceMs) \(partials)")
    }
    // Speech that goes on after a pause pass needs this ending's own pause or early pass before the end counts.
    var resumed = EndOfTurnFeed(detector: FakeDetector(endAfter: 1200), silenceMs: 2000)
    for jobs in [[job(.pause, 5, 1000)], [job(.partial, 5, 1100, voicedEnd: 1100)]] { _ = await resumed.step(jobs, piece: piece) }
    #expect(await resumed.step([], piece: piece).isEmpty)   // the end, before this ending's short pause: no pass
    #expect(await resumed.step([job(.pause, 5, 1300)], piece: piece).map(\.endOfTurn) == [true])
    var none = EndOfTurnFeed(detector: nil)                    // no model: nothing is tagged or added
    #expect(await none.step([job(.pause, 3, 5000)], piece: piece).map(\.endOfTurn) == [false])
}
