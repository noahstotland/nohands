import AVFoundation
import FluidAudio
import Foundation
import NoHandsCore

/// Hears whether the speaker has finished an utterance, from the audio itself (NH-228).
public protocol EndOfTurnDetecting: Sendable {
    /// Feeds the next 16 kHz mono samples of the open utterance. True while the detector says the speaker has finished:
    /// it marked the end and has heard no new words since.
    func feed(_ samples: [Float]) async -> Bool
    /// A new utterance starts.
    func reset() async
}

/// FluidAudio's end-of-utterance model: the Parakeet EOU 120M streaming recognizer (160 ms chunks), trained to emit an
/// end-of-utterance token where a turn ends. Phrase-final lengthening, a falling or low level pitch and a finished
/// phrase mark an end; a held pitch or a trailing function word mark more to come, which silence length alone cannot
/// tell apart. Debounce 0: the first chunk with the token and no new words counts. Its own transcript is not used.
/// Downloads the model (FluidAudio's cache) on first `load()`.
public actor EndOfTurnModel: EndOfTurnDetecting {
    private let manager: StreamingEouAsrManager
    private var failed = false

    private init(manager: StreamingEouAsrManager) { self.manager = manager }

    public static func load() async throws -> EndOfTurnModel {
        let manager = StreamingEouAsrManager(chunkSize: .ms160, eouDebounceMs: 0)
        try await manager.loadModels()
        return EndOfTurnModel(manager: manager)
    }

    public func feed(_ samples: [Float]) async -> Bool {
        guard !failed else { return false }
        if !samples.isEmpty {
            do {
                guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
                      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
                      let channel = buffer.floatChannelData?[0] else { return false }
                buffer.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
                _ = try await manager.process(audioBuffer: buffer)
            } catch {
                // One failure turns the signal off for the session: the waits are as without the model.
                failed = true
                PipelineLog.error("[eou] end-of-utterance model failed; waits by silence only", detail: "\(error)")
                return false
            }
        }
        // The model marks the end once per utterance; words decoded after the mark mean the speaker went on.
        guard await manager.eouDetected, let mark = await manager.getEouTimestampsMs().last else { return false }
        return (await manager.getTokenTimestampsMs().last ?? 0) <= mark
    }

    public func reset() async { await manager.reset() }
}

/// Feeds the end-of-utterance detector from the audio stage (`SpeechFrontEnd`), so the app and the bench judge the same
/// audio. The first recognizer job of an utterance gives its audio from the start (a job's segment holds it); after
/// that each microphone piece is fed as it comes, until the utterance closes or is abandoned, which resets the detector.
/// Nothing is fed between utterances (no cost while nobody speaks). `pause` and `early` jobs are tagged with what the
/// detector says at that point. When it marks the end only after those passes went by, one more `pause` pass is added
/// at that moment, over everything heard so far, tagged as the end of the turn: never sooner than the short pause or
/// the early close, which have already passed, and only while it would come at least half a second before the full
/// silence (`silenceMs`): later, it saves little and decodes the speech a second time over a different window, which
/// can hear it differently. With no detector nothing is fed or tagged.
struct EndOfTurnFeed {
    let detector: (any EndOfTurnDetecting)?
    private var segment: Int?
    private var ended = false
    /// The end was offered to the merge buffer (a tagged pass), or a pause or early pass has gone by.
    private var offered = false
    private var passed = false
    /// The latest partial or pause pass's segment (it holds the audio up to its piece), and the pieces since.
    private var base: UtteranceSegment?
    private var since: [Float] = []
    /// The added pass runs only while fewer samples than this came after the latest partial or pause pass.
    private let latest: Int

    init(detector: (any EndOfTurnDetecting)?, silenceMs: Int = 1000) {
        self.detector = detector
        latest = max(0, silenceMs - 500) * 16
    }

    /// The jobs one microphone `piece` produced, tagged, plus the added pass if the detector marked the end with it.
    mutating func step(_ jobs: [VoicePipeline.ASRJob], piece: [Float]) async -> [VoicePipeline.ASRJob] {
        guard let detector else { return jobs }
        var out = jobs
        var pieceHeard = false
        for i in out.indices {
            let job = out[i]
            switch job.kind {
            case .full, .abandoned:
                if segment != nil { await detector.reset() }
                segment = nil
                base = nil
            case .partial, .pause, .early:
                if job.segment.id != segment {
                    if segment != nil { await detector.reset() }
                    segment = job.segment.id
                    ended = false
                    offered = false
                    passed = false
                    ended = await detector.feed(job.segment.samples)   // the utterance so far, this piece included
                    pieceHeard = true
                } else if !pieceHeard {
                    ended = await detector.feed(piece)                 // judged with this piece heard
                    pieceHeard = true
                }
                if job.kind != .early {   // a partial or pause segment runs to this piece; an early one stops at a VAD chunk
                    base = job.segment
                    since = []
                }
                guard job.kind != .partial else { continue }
                out[i].endOfTurn = ended
                passed = true
                if ended { offered = true }
            }
        }
        guard segment != nil else { return out }
        if !pieceHeard { ended = await detector.feed(piece) }
        if !jobs.contains(where: { $0.kind == .partial || $0.kind == .pause }) { since += piece }
        if ended, passed, !offered, let base, since.count < latest {
            offered = true
            var job = VoicePipeline.ASRJob(kind: .pause, segment: UtteranceSegment(id: base.id, samples: base.samples + since,
                                                                                 voicedEnd: base.voicedEnd), at: .now)
            job.endOfTurn = true
            out.append(job)
        }
        return out
    }
}
