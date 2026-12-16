import AVFoundation
import FluidAudio
import Foundation
import NoHandsCore
import os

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
                // A cancelled call is not a model failure. The next utterance starts from a reset.
                if error is CancellationError || Task.isCancelled { return false }
                // One failure turns the signal off until the app is relaunched: the waits are as without the model.
                failed = true
                PipelineLog.error("[eou] end-of-utterance model failed; waits by silence only", detail: "\(error)")
                return false
            }
        }
        // The model marks the end once per utterance; words decoded after the mark mean the speaker went on. The mark
        // is the end of the chunk it was heard in, and a word's time is within its chunk: a word after the mark is not
        // before it.
        guard await manager.eouDetected, let mark = await manager.getEouTimestampsMs().last else { return false }
        return (await manager.getTokenTimestampsMs().last ?? 0) < mark
    }

    public func reset() async { await manager.reset() }
}

/// Feeds the end-of-utterance detector from the audio stage (`SpeechFrontEnd`), so the app and the bench judge the same
/// audio. The first recognizer job of an utterance resets the detector and gives it the audio from the start (a job's
/// segment holds it); after that each microphone piece is fed as it comes, until the utterance closes or is abandoned.
/// Nothing is fed between utterances (no cost while nobody speaks), nor past the early limit (4 s of an utterance, as
/// `EarlyCloseLedger`): no pause or early pass closes after that. `pause` and `early` jobs are tagged with what the
/// detector says at that point. When it marks the end only after those passes went by, one more `pause` pass is added
/// at that moment, over everything heard so far, tagged as the end of the turn: after the short pause or the early
/// close of the utterance's last words (a partial that hears new voice disarms it; one that is still on its way when
/// the mark comes does not), and only within `silenceMs` minus half a second of the short pause (or,
/// with no pause pass, of the last partial that heard new voice; partials that come on through the quiet do not move
/// it): later, it saves little and decodes the speech a second time over a different window, which can hear it
/// differently. With no detector nothing is fed or tagged.
struct EndOfTurnFeed {
    static let maxSamples = 4 * 16_000
    let detector: (any EndOfTurnDetecting)?
    private var segment: Int?
    private var heard = 0
    private var ended = false
    /// The end was offered to the merge buffer (a tagged pass), or a pause or early pass has gone by.
    private var offered = false
    private var passed = false
    /// The latest partial or pause pass (its segment holds the audio up to its piece), and the pieces since.
    private var base: VoicePipeline.ASRJob?
    private var since: [Float] = []
    /// Samples since the latest pause pass or partial that heard new voice, and that partial's voiced end.
    private var quiet = 0
    private var voicedEnd = 0
    /// The added pass runs only while `quiet` is under this.
    private let quietLimit: Int

    /// Asked before adding a pass: the merge buffer's `wantsPausePass` (command mode only).
    let wantsPass: @Sendable () async -> Bool

    init(detector: (any EndOfTurnDetecting)?, silenceMs: Int = 1000, wantsPass: @escaping @Sendable () async -> Bool = { true }) {
        self.detector = detector
        self.wantsPass = wantsPass
        quietLimit = max(0, silenceMs - 500) * 16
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
                segment = nil
                base = nil
            case .partial, .pause, .early:
                if job.segment.id != segment {
                    await detector.reset()
                    segment = job.segment.id
                    heard = 0
                    voicedEnd = 0
                    offered = false
                    passed = false
                    ended = await hear(job.segment.samples)   // the utterance so far, this piece included
                    pieceHeard = true
                } else if !pieceHeard {
                    ended = await hear(piece)                 // judged with this piece heard
                    pieceHeard = true
                }
                if job.kind != .early {   // a partial or pause segment runs to this piece; an early one stops at a VAD chunk
                    base = job
                    since = []
                    if job.kind == .pause || job.segment.voicedEnd > voicedEnd { quiet = -piece.count }
                    if job.kind == .partial, job.segment.voicedEnd > voicedEnd {
                        // The speaker went on after a pause: the added pass waits for this ending's own pause or early pass.
                        passed = false
                        offered = false
                    }
                    voicedEnd = job.segment.voicedEnd
                }
                guard job.kind != .partial else { continue }
                out[i].endOfTurn = ended
                passed = true
                if ended { offered = true }
            }
        }
        guard segment != nil else { return out }
        if !pieceHeard { ended = await hear(piece) }
        if !jobs.contains(where: { $0.kind == .partial || $0.kind == .pause }) { since += piece }
        quiet += piece.count
        if ended, passed, !offered, let base, quiet < quietLimit, await wantsPass() {
            offered = true
            let segment = base.segment
            var job = VoicePipeline.ASRJob(kind: .pause, segment: UtteranceSegment(id: segment.id, samples: segment.samples + since,
                                                                                 voicedEnd: segment.voicedEnd),
                                           at: .now, voiceEnd: base.voiceEnd)
            job.endOfTurn = true
            out.append(job)
        }
        return out
    }

    private mutating func hear(_ samples: [Float]) async -> Bool {
        guard let detector, heard + samples.count <= Self.maxSamples else { return false }
        heard += samples.count
        return await detector.feed(samples)
    }
}

/// Bounds how long the audio loop waits for the end-of-utterance detector, so a slow or stuck model call never stands
/// between the microphone and the stop check (NH-228). One per loaded model: every call goes through it, in order, on
/// one worker. A feed not answered within `limitMs`, or one that leaves the utterance's waits more than `limitMs` past
/// the audio fed (a model slower than real time), answers "not ended", and the detector sits out the rest of that
/// utterance (it missed audio, or would fall behind): until the late call has finished and the next utterance starts.
/// Nothing more is queued behind a late call.
public final class BoundedDetector: EndOfTurnDetecting {
    private enum Op: Sendable { case feed([Float], call: Int), reset }
    private struct State: Sendable {
        var call = 0          // the latest feed's number: a late answer or timer never answers a later feed
        var waiter: CheckedContinuation<Bool, Never>?
        var timer: Task<Void, Never>?
        var busy = false      // a feed is with the worker
        var sittingOut = false
        var heardMs = 0.0     // this utterance: audio fed, and time the loop waited for the answers
        var waitedMs = 0.0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let ops: AsyncStream<Op>.Continuation
    private let limitMs: Int
    /// The time since any fixed start, and a wait: the continuous clock in the app. Test hooks.
    private let now: @Sendable () -> Duration
    private let sleep: @Sendable (Duration) async throws -> Void

    public convenience init(_ inner: any EndOfTurnDetecting, limitMs: Int = 300) {
        let start = ContinuousClock.now
        self.init(inner, limitMs: limitMs, now: { start.duration(to: .now) }, sleep: { try await Task.sleep(for: $0) })
    }

    init(_ inner: any EndOfTurnDetecting, limitMs: Int, now: @escaping @Sendable () -> Duration,
         sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.limitMs = limitMs
        self.now = now
        self.sleep = sleep
        let (stream, ops) = AsyncStream<Op>.makeStream()
        self.ops = ops
        let state = self.state
        Task.detached {
            for await op in stream {
                switch op {
                case .reset: await inner.reset()
                case .feed(let samples, let call):
                    let ended = await inner.feed(samples)
                    let waiter = state.withLock { s -> CheckedContinuation<Bool, Never>? in
                        s.busy = false
                        guard s.call == call, let waiter = s.waiter else { return nil }
                        s.waiter = nil
                        s.timer?.cancel()
                        s.timer = nil
                        return waiter
                    }
                    waiter?.resume(returning: ended)
                }
            }
        }
    }

    deinit { ops.finish() }

    public func feed(_ samples: [Float]) async -> Bool {
        let call = state.withLock { s -> Int? in
            guard !s.busy, !s.sittingOut else { s.sittingOut = true; return nil }
            s.busy = true
            s.call += 1
            return s.call
        }
        guard let call else { return false }
        let limit = limitMs
        let t0 = now()
        let ended = await withCheckedContinuation { waiter in
            let state = self.state, sleep = self.sleep
            state.withLock { s in
                s.waiter = waiter
                s.timer = Task.detached {
                    do { try await sleep(.milliseconds(limit)) } catch { return }
                    let late = state.withLock { s -> CheckedContinuation<Bool, Never>? in
                        guard s.call == call, let waiter = s.waiter else { return nil }
                        s.waiter = nil
                        s.timer = nil
                        s.sittingOut = true
                        return waiter
                    }
                    guard let late else { return }
                    late.resume(returning: false)
                    PipelineLog.warning("[eou] end-of-utterance model took over \(limit) ms; this utterance waits by silence")
                }
            }
            ops.yield(.feed(samples, call: call))
        }
        let waited = (now() - t0) / .milliseconds(1)
        let behind = state.withLock { s -> Bool in
            s.heardMs += Double(samples.count) / 16
            s.waitedMs += waited
            guard !s.sittingOut, s.waitedMs > s.heardMs + Double(limit) else { return false }
            s.sittingOut = true
            return true
        }
        if behind { PipelineLog.warning("[eou] end-of-utterance model slower than the audio; this utterance waits by silence") }
        return ended && !behind
    }

    public func reset() async {
        state.withLock { s in
            if !s.busy { s.sittingOut = false }
            s.heardMs = 0
            s.waitedMs = 0
        }
        ops.yield(.reset)
    }
}
