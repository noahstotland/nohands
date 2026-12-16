import Testing
import Foundation
import os
import NoHandsCore
@testable import NoHandsMac

/// Replies in call order and records how many samples each call got.
private actor ScriptedTranscriber: Transcribing {
    private var replies: [Result<String, Error>]
    private(set) var sampleCounts: [Int] = []
    init(_ replies: [Result<String, Error>]) { self.replies = replies }
    func transcribe(_ samples: [Float]) async throws -> String {
        sampleCounts.append(samples.count)
        return try replies.isEmpty ? "" : replies.removeFirst().get()
    }
}

private let chunk = 4096

private func job(_ kind: VoicePipeline.ASRJob.Kind, chunks: Int, voiced: Int, id: Int = 1, extra: Int = 0) -> VoicePipeline.ASRJob {
    VoicePipeline.ASRJob(kind: kind, segment: UtteranceSegment(id: id, samples: [Float](repeating: 0.1, count: chunks * chunk + extra),
                                                               voicedEnd: voiced * chunk), at: .now, voiceEnd: nil)
}

/// Waits until `merge` holds no words, so everything it will release has been emitted: once the ASR loop has
/// returned, an emit only ever comes from held words. Records a failure when words are still held after `limit`
/// (well under the merge buffer's 20 s safety timeout).
private func released(_ merge: MergeBuffer, within limit: Duration = .seconds(5)) async {
    let deadline = ContinuousClock.now + limit
    while await merge.isHolding {
        guard ContinuousClock.now < deadline else { Issue.record("the merge buffer still holds words after \(limit)"); return }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// Runs `jobs` through the ASR loop into a command-mode MergeBuffer built like the pipeline's; returns what it emitted
/// and the sample counts the transcriber was given.
private func drive(_ jobs: [VoicePipeline.ASRJob], replies: [Result<String, Error>], vocabulary: Vocabulary = Vocabulary(),
                   attention: AttentionGate = .off,
                   rescore: VoicePipeline.Rescore? = nil, names: VoicePipeline.NameFix? = nil,
                   mode: Mode = .command) async throws -> (emitted: [String], counts: [Int], partials: [PartialTranscript]) {
    let grammar = CommandGrammar()
    let policy = EndpointPolicy(grammar: grammar, attention: attention)
    let (out, outCont) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
    let merge = MergeBuffer(
        merger: UtteranceMerger(windowMs: 20, unfinishedWindowMs: 20), gate: attention,
        isComplete: { VoicePipeline.isComplete($0, mode: $1, grammar: grammar, attention: attention) },
        wait: { policy.wait(for: $0, mode: $1) }, heldForSafety: { policy.isHeldForSafety($0, mode: $1) },
        onHold: { _ in }, emit: { text, _ in outCont.yield(text) })
    await merge.set(mode: mode)
    let queue = PipelineQueue<VoicePipeline.ASRJob>(capacity: 100)
    for j in jobs { queue.push(j, .normal) }
    queue.finish()
    let t = ScriptedTranscriber(replies)
    let partials = OSAllocatedUnfairLock<[PartialTranscript]>(initialState: [])
    await VoicePipeline.runASR(queue, transcriber: t, merge: merge, vocabulary: vocabulary, attention: attention, rescore: rescore,
                               names: names, onPartial: { p, _ in partials.withLock { $0.append(p) } })
    await released(merge)      // text that is not released at once waits out its merge window
    outCont.finish()
    var emitted: [String] = []
    for await text in out { emitted.append(text) }
    return (emitted, await t.sampleCounts, partials.withLock { $0 })
}

@Test func afterAnEarlyCloseOnlyNewVoicedAudioIsTranscribed() async throws {
    // The early pass heard 2 chunks and "new tab" ran. The full segment is 6 chunks long.
    let table: [(name: String, lateVoicedTo: Int, late: String, emitted: [String], counts: [Int])] = [
        ("noise only: no voiced chunk after the close", 1, "go back", ["new tab"], [2 * chunk]),
        ("stop said after the command still halts", 5, "stop", ["new tab", "stop"], [2 * chunk, 4 * chunk]),
        ("words after the command are their own utterance", 5, "scroll down", ["new tab", "scroll down"], [2 * chunk, 4 * chunk]),
    ]
    for row in table {
        let r = try await drive([job(.early, chunks: 2, voiced: 1), job(.full, chunks: 6, voiced: row.lateVoicedTo)],
                                replies: [.success("new tab"), .success(row.late)])
        #expect(r.emitted == row.emitted, "\(row.name)")
        #expect(r.counts == row.counts, "\(row.name)")
    }
}

@Test func anEarlyPassThatDoesNotCloseLeavesTheFullPassWholeAndAudible() async throws {
    let early: [(name: String, reply: Result<String, Error>)] = [
        ("throws", .failure(Boom())), ("hears nothing", .success("")), ("does not parse", .success("make it")),
        ("is free text", .success("type hello")),
    ]
    for row in early {
        let r = try await drive([job(.early, chunks: 2, voiced: 2), job(.full, chunks: 4, voiced: 4)],
                                replies: [row.reply, .success("go back")])
        #expect(r.emitted == ["go back"], "\(row.name)")
        #expect(r.counts == [2 * chunk, 4 * chunk], "\(row.name)")      // the full pass got the whole utterance
    }
}

@Test func earlyPassesAreSkippedWithoutVoiceOrPastFourSeconds() async throws {
    let long = 4 * 16_000 / chunk + 2     // just over 4 s of audio
    let r = try await drive([job(.early, chunks: 3, voiced: 0), job(.early, chunks: long, voiced: long),
                             job(.full, chunks: 3, voiced: 3)], replies: [.success("go back")])
    #expect(r.counts == [3 * chunk])      // only the full pass ran
    #expect(r.emitted == ["go back"])
}

@Test func vocabularyRewritesTranscriptsButNeverAStop() async throws {
    let vocabulary = try JSONDecoder().decode(Vocabulary.self, from: Data(#"[{"hear":"raptures","say":"Raptors"},{"hear":"search","say":"find"},{"hear":"nether","say":"never"},{"hear":"dictating","say":"dictation"}]"#.utf8))
    let table: [(name: String, heard: String, emitted: String)] = [
        ("a command", "search for raptures", "find for Raptors"),
        ("a stop", "stop", "stop"),
        ("an addressed stop keeps the attention word as heard", "computer, stop", "computer, stop"),
        ("an addressed command is rewritten", "computer, search for raptures", "computer, find for Raptors"),
        ("a rewrite that would make a stop is not made", "nether mind", "nether mind"),
        ("a mode phrase is passed as heard", "stop dictating", "stop dictating"),
    ]
    for row in table {
        let r = try await drive([job(.full, chunks: 2, voiced: 2)], replies: [.success(row.heard)], vocabulary: vocabulary,
                                attention: AttentionGate(configured: "computer"))
        #expect(r.emitted == [row.emitted], "\(row.name)")
    }
}

@Test func shortPausePassReleasesOnlyShortCommandsAndPartialsReleaseNothing() async throws {
    // A pause pass over 1.5 chunks, then the VAD's early pass and the full pass with no voice after the pause.
    let table: [(name: String, jobs: [VoicePipeline.ASRJob], replies: [String], emitted: [String], stops: [Bool])] = [
        ("easy to undo: released at the pause; later passes find no new voice",
         [job(.pause, chunks: 1, voiced: 1, extra: 2048), job(.early, chunks: 2, voiced: 1), job(.full, chunks: 4, voiced: 1)],
         ["show numbers"], ["show numbers"], [true]),
        ("a click waits for the early pass",
         [job(.pause, chunks: 1, voiced: 1, extra: 2048), job(.early, chunks: 2, voiced: 2), job(.full, chunks: 4, voiced: 2)],
         ["click five", "click five"], ["click five"], [true, true]),
        ("a destructive command waits, then acts on the words the early pass heard when nothing followed",
         [job(.early, chunks: 2, voiced: 1), job(.full, chunks: 6, voiced: 1)],
         ["close window"], ["close window"], [true]),
        ("...but is decoded again when more was said",
         [job(.early, chunks: 2, voiced: 1), job(.full, chunks: 6, voiced: 4)],
         ["close window", "close window please"], ["close window please"], [true]),
        ("partials only report what they heard",
         [job(.partial, chunks: 1, voiced: 1), job(.partial, chunks: 1, voiced: 1, extra: 1024), job(.full, chunks: 3, voiced: 2)],
         ["stop", "stop", "stop"], ["stop"], [false, true]),
    ]
    for row in table {
        let r = try await drive(row.jobs, replies: row.replies.map { .success($0) })
        #expect(r.emitted == row.emitted, "\(row.name)")
        // Which partials were stable (or at a pause): what the stop fast path may act on.
        #expect(r.partials.map { !$0.stable.isEmpty } == row.stops, "\(row.name)")
    }
}

@Test func acousticScoringSeesOnlyALoneUtteranceWithoutTheAttentionWord() async throws {
    // A stand-in scorer that hears every "tap" as "tab" and records what it was asked about.
    let asked = OSAllocatedUnfairLock<[String]>(initialState: [])
    let rescore: VoicePipeline.Rescore = { text, _, _ in
        asked.withLock { $0.append(text) }
        return text == "tap" ? "tab" : text
    }
    let table: [(name: String, replies: [String], attention: AttentionGate, emitted: [String], asked: [String])] = [
        ("a lone utterance is scored", ["tap"], .off, ["tab"], ["tap"]),
        ("words joining held words are not: \"close\" + \"tab\" would close a tab", ["close", "tap"], .off, ["close tap"], ["close"]),
        ("nothing is scored with an attention word", ["computer tap"], AttentionGate(configured: "computer"), ["computer tap"], []),
    ]
    for row in table {
        asked.withLock { $0 = [] }
        let jobs = row.replies.indices.map { job(.full, chunks: 2, voiced: 2, id: $0 + 1) }
        let r = try await drive(jobs, replies: row.replies.map { .success($0) }, attention: row.attention, rescore: rescore)
        #expect(r.emitted == row.emitted, "\(row.name)")
        #expect(asked.withLock { $0 } == row.asked, "\(row.name)")
    }
}

@Test func abandonedSpeechClearsItsRowAfterAQueuedPartialAndADroppedUtteranceReleasesAWaitingMerge() async throws {
    let rows = OSAllocatedUnfairLock<[String]>(initialState: [])
    let (out, cont) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
    let merge = MergeBuffer(merger: UtteranceMerger(windowMs: 20, unfinishedWindowMs: 20), isComplete: { _, _ in false },
                            onHold: { t in rows.withLock { $0.append(t) } }, emit: { t, _ in cont.yield(t) })
    // A partial still queued when the VAD gave the speech up opens its row; the abandon, queued after it, clears it.
    let queue = PipelineQueue<VoicePipeline.ASRJob>(capacity: 10)
    queue.push(job(.partial, chunks: 1, voiced: 1), .latest)
    queue.push(job(.abandoned, chunks: 0, voiced: 0), .keep)
    queue.finish()
    await VoicePipeline.runASR(queue, transcriber: ScriptedTranscriber([.success("click the")]), merge: merge)
    #expect(rows.withLock { $0 } == ["click the", ""])
    // Words held while more speech came, whose closed utterance the recognizer queue dropped: released after their
    // window, not after the 20 s safety timeout.
    await merge.transcript("click the", trace: LatencyTrace())
    await merge.speechStarted()
    await VoicePipeline.recognizerDropped([job(.full, chunks: 2, voiced: 2)], merge: merge)
    await released(merge)
    cont.finish()
    var emitted: [String] = []
    for await text in out { emitted.append(text) }
    #expect(emitted == ["click the"])
}

@Test func speechTooShortToTranscribeNeverPushesAClosedUtteranceOutOfTheRecognizerQueue() {
    var queue = BoundedQueue<VoicePipeline.ASRJob>(capacity: 4, hardLimit: 8)   // the pipeline's
    _ = queue.push(job(.full, chunks: 2, voiced: 2), VoicePipeline.queuePriority(.full))   // say, a stop
    var dropped: [VoicePipeline.ASRJob] = []
    for id in 2...12 { dropped += queue.push(job(.abandoned, chunks: 0, voiced: 0, id: id), VoicePipeline.queuePriority(.abandoned)) }
    #expect(queue.popFirst()?.kind == .full)
    #expect(dropped.count == 8 && dropped.allSatisfy { $0.kind == .abandoned })
}

/// A recipient name is fixed by sound only in command mode: dictated words are typed as heard (plan P2).
@Test func aNameIsFixedInCommandModeAndNeverInDictation() async throws {
    let fix: VoicePipeline.NameFix = { text, _, _ in text.replacingOccurrences(of: "Shivon", with: "Siobhan") }
    for (mode, emitted) in [(Mode.command, ["text Siobhan I'm late"]), (.dictation, ["text Shivon I'm late"])] {
        let got = try await drive([job(.full, chunks: 4, voiced: 4)], replies: [.success("text Shivon I'm late")], names: fix, mode: mode)
        #expect(got.emitted == emitted, "\(mode)")
    }
}
