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

@Test func theFeedHearsEachUtteranceOnceAndTagsOnlyPauseAndEarlyPasses() async {
    let detector = FakeDetector(endAfter: 1500)
    var feed = EndOfTurnFeed(detector: detector)
    // (job, tagged as the end of the turn)
    let table: [(VoicePipeline.ASRJob, Bool)] = [
        (job(.partial, 1, 1000), false), (job(.pause, 1, 1200), false), (job(.early, 1, 1600), true),
        (job(.partial, 1, 1600), false),                       // a partial is never tagged; nothing new to feed
        (job(.full, 1, 2000), false),                          // closed: the next utterance starts afresh
        (job(.pause, 2, 800), false),
    ]
    for (j, tagged) in table { #expect(await feed.tag([j]).first?.endOfTurn == tagged, "\(j.kind) \(j.segment.id)") }
    #expect(await detector.feeds == [1000, 200, 400, 800])    // only the audio not yet heard
    #expect(await detector.resets == 1)
    var none = EndOfTurnFeed(detector: nil)                    // no model: nothing is tagged
    #expect(await none.tag([job(.pause, 3, 5000)]).first?.endOfTurn == false)
}
