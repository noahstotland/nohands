import Testing
import Foundation
import NoHandsCore
@testable import NoHandsMac

// NH-220: the speaker check in the pipeline, the tap that finds an utterance's audio, and the voice print file.

private struct NoASR: Transcribing { func transcribe(_ samples: [Float]) async throws -> String { "" } }

/// Audio of level 0.5 is the user; anything else another voice; level 0.9 makes the model fail. Counts calls.
private final class FakeEmbedder: SpeakerEmbedding, @unchecked Sendable {
    var calls = 0
    static func voice(_ i: Int) -> [Float] { (0..<VoicePrint.dimension).map { $0 == i ? 1 : 0 } }
    func embed(_ samples: [Float]) async throws -> [Float] {
        calls += 1
        if samples.first == 0.9 { throw CancellationError() }
        return Self.voice(samples.first == 0.5 ? 0 : 1)
    }
}

@MainActor @Test func speakerCheckInThePipeline() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nohands-gate-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    // (enrolled, level of the audio (nil: none recorded), transcript, acted, row note, embeddings)
    let table: [(Bool, Float?, String, Bool, String?, Int)] = [
        (true, 0.5, "click", true, nil, 1), (true, 0.2, "click", false, "another voice ignored", 1),
        (true, 0.2, "stop", true, nil, 0), (false, 0.2, "click", true, nil, 0),
        (true, 0.9, "click", true, nil, 1), (true, nil, "click", true, nil, 0),   // a check that can't run accepts
    ]
    for (n, (enrolled, level, text, acted, note, embeddings)) in table.enumerated() {
        let input = FakeInput(), overlay = FakeOverlay(), embedder = FakeEmbedder()
        let log = CommandLogStore(url: dir.appendingPathComponent("log-\(n).json"))
        let executor = ActionExecutor(input: input, ax: FakeElements(), overlay: overlay, config: AppConfig(), frontTimeout: .milliseconds(100))
        let p = VoicePipeline(config: AppConfig(), transcriber: NoASR(), resolver: nil, executor: executor, overlay: overlay,
                              ax: FakeElements(), commandLog: log)
        p.speakerEmbedder = embedder
        p.setVoicePrint(enrolled ? VoicePrint(embeddings: [FakeEmbedder.voice(0)]) : nil)
        var trace = LatencyTrace()
        trace.speechEnd = .now
        if let level { p.speakerTap.record(at: trace.speechEnd!, segment: 1, samples: [Float](repeating: level, count: 24_000)) }
        await p.handle(transcript: text, trace: trace)
        let row = "\(enrolled) \(String(describing: level)) \(text)"
        #expect(input.calls.contains("click:10,20") == (acted && text == "click"), "\(row)")
        #expect(overlay.reports.contains { $0.status == .ignored(VoiceGate.otherVoiceText) } == (note != nil), "\(row)")
        if note != nil {   // no words anywhere: the row and the command log keep only the note
            #expect(overlay.reports.allSatisfy { $0.text.isEmpty } && log.log.entries.map(\.phrase) == [""], "\(row)")
        }
        #expect(embedder.calls == embeddings, "\(row)")   // a stop is never scored
    }
}

@Test func tapFindsTheUtterancesAudio() {
    let t0 = ContinuousClock.now, t1 = t0 + .milliseconds(300), t2 = t0 + .seconds(1)
    let tap = SpeakerTap()
    tap.set(on: true)
    tap.record(at: t0, segment: 1, samples: [1, 1])            // an early close of segment 1
    tap.record(at: t1, segment: 1, samples: [1, 1, 2, 2, 2])   // its full pass: more speech came after the early close
    tap.record(at: t2, segment: 2, samples: [3])
    // (instant, audio): only the part after the early close, and nothing twice
    let table: [(ContinuousClock.Instant?, [Float]?)] = [(t0, [1, 1]), (t1, [2, 2, 2]), (t0, nil), (nil, nil), (t2, [3])]
    for (at, audio) in table { #expect(tap.take(at: at) == audio) }
    tap.set(on: false)
    tap.record(at: t2, segment: 3, samples: [4])
    #expect(tap.take(at: t2) == nil)   // off records nothing
}

@Test func voicePrintFileRoundTripAndDelete() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("nohands-print-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: dir) }
    let url = dir.appendingPathComponent("nohands/voiceprint.json")
    let print = try #require(VoicePrint(embeddings: [FakeEmbedder.voice(0), FakeEmbedder.voice(1)]))
    try VoicePrintStore.save(print, to: url)
    #expect(VoicePrintStore.load(from: url).flatMap { $0.score(print.vector) }.map { $0 > 0.99999 } == true)
    let fileMode = try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    let dirMode = try fm.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? Int
    #expect(fileMode == 0o600 && dirMode == 0o700)
    try Data("{}".utf8).write(to: url)
    #expect(VoicePrintStore.load(from: url) == nil)   // damaged: no print, verification off
    #expect(try VoicePrintStore.delete(at: url) && !fm.fileExists(atPath: url.path))
    #expect(try !VoicePrintStore.delete(at: url))
}

/// Fails to make its voice sample the first `failures` times it is asked.
@MainActor private final class SampleSpeaker: FeedbackSpeaking {
    var current: SpokenLine?
    var asked = 0
    let failures: Int
    init(failures: Int) { self.failures = failures }
    func speak(_ text: String) {}
    func cut() {}
    func voiceSample() async -> [Float]? {
        asked += 1
        return asked > failures ? [Float](repeating: 0.2, count: 16_000) : nil
    }
}

@MainActor @Test func aFailedOwnVoiceSampleIsTriedAgainOnTheNextLine() async throws {
    let gate = VoiceGate(print: try #require(VoicePrint(embeddings: [FakeEmbedder.voice(0)])), embedder: FakeEmbedder(),
                         thresholds: .standard, tap: SpeakerTap())
    let speaker = SampleSpeaker(failures: 1)
    // (lines said, sample asks so far, a print made)
    for (line, asks, made) in [(1, 1, false), (2, 2, true), (3, 2, true)] {
        gate.warmOwnVoice(speaker)   // NoHands starts a line
        let own = await gate.ownPrint?.value
        #expect(speaker.asked == asks && (own != nil) == made, "line \(line)")
    }
}
