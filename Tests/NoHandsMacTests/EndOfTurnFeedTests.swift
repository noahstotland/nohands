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

private func job(_ kind: VoicePipeline.ASRJob.Kind, _ id: Int, _ samples: Int) -> VoicePipeline.ASRJob {
    VoicePipeline.ASRJob(kind: kind, segment: UtteranceSegment(id: id, samples: [Float](repeating: 0.1, count: samples), voicedEnd: samples),
                         at: .now)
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
    #expect(await detector.resets == 1)
    // An end heard too close to the full silence adds no pass: the full pass is about to decide.
    for (silenceMs, added) in [(510, false), (520, true)] {   // within 160 or 320 samples of the pause pass
        var late = EndOfTurnFeed(detector: FakeDetector(endAfter: 1300), silenceMs: silenceMs)
        for jobs in [[job(.pause, 4, 1000)], [], []] { _ = await late.step(jobs, piece: piece) }
        #expect(await late.step([], piece: piece).isEmpty != added, "\(silenceMs)")   // the end, 300 samples on
    }
    var none = EndOfTurnFeed(detector: nil)                    // no model: nothing is tagged or added
    #expect(await none.step([job(.pause, 3, 5000)], piece: piece).map(\.endOfTurn) == [false])
}
