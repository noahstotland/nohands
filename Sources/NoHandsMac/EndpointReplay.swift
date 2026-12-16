import Foundation
import NoHandsCore
import os

/// Replays one recording through the same pieces the live pipeline uses (`SpeechFrontEnd`: VAD, assembler, pause
/// tracker and partial passes; the early-close ledger, the ASR loop and the merge buffer's endpoint policy) so
/// `nohands-cli endpoint-test` and `speech-bench` can measure endpointing without a microphone. The audio is fed in the
/// pieces the microphone delivers (1024 samples with partial transcripts on, else 4096), optionally paced to real time.
public enum EndpointReplay {
    public struct Report: Sendable {
        /// The true end of speech in the file (last 20 ms window with RMS above 0.005), in seconds.
        public var trueEnd: Double
        /// How many early passes were started, and the text of the accepted one, else of the first.
        public var earlyFired: Int
        public var earlyText: String?
        /// The early text was released to the pipeline (what the app would act on at ~350 ms).
        public var earlyAccepted: Bool
        /// Transcript of the whole utterance, as the full pass hears it with no early close.
        public var fullText: String?
        /// Early text and full text give the same actions (both stop phrases count as equal). nil when either is missing.
        public var sameAction: Bool?
        /// Accepted early close: true speech end to early text ready, in ms (audio time of the chunk that raised the
        /// early silence, minus the true end, plus the measured wall time of the early transcription).
        public var earlyReadyMs: Double?
        /// The same clock for the full path: true end to the closed utterance's text ready.
        public var fullReadyMs: Double?
        /// Transcripts released to the pipeline for this file; more than one means something extra would be acted on.
        public var emitted: [String]
        /// What closed the measured pass: an accepted early close, a full close, or nil when no utterance closed.
        public var closedBy: CloseKind?
        /// Audio time of the chunk that closed the measured pass, minus `trueEnd`, in ms. Not clamped: room noise can
        /// move `trueEnd` late and make this small or negative.
        public var speechEndLagMs: Double?
        /// Wall time of the measured pass's transcription, in ms.
        public var asrMs: Double?
        /// The last text released to the pipeline, else the measured pass's transcript.
        public var actedText: String?
        /// How many utterances closed in the file. More than one means a pause split it; the last one is measured.
        public var utterances: Int
        /// Wall time from the last release's transcription finishing to the release (the merge window), in ms.
        public var holdMs: Double? = nil
        /// Wall time of every transcription pass in the file (not the reference pass), in ms.
        public var asrTotalMs: Double = 0
        /// Length of the given audio, without the silence appended here.
        public var audioSeconds: Double = 0
        /// When a stop partial would have stopped a running task: the audio time of the pass that heard it, minus
        /// `trueEnd`, plus its decode time, in ms. nil when no partial was a stop (or partials are off).
        public var fastStopMs: Double? = nil
        /// The file was cut off (NH-228): a close was acted on before the true end of speech, or more than one utterance
        /// was released, so the speaker's words were split.
        public var cutOff = false
        /// Every partial the passes over the open utterance heard, in order, each with when it was ready: the audio time
        /// of its pass minus `trueEnd`, plus its decode time, in ms (speculative start, plan P1).
        public var partials: [(partial: PartialTranscript, atMs: Double)] = []
    }

    /// `early` covers the short-pause close too: both close the utterance before the VAD's full silence.
    public enum CloseKind: Sendable, Equatable { case early, full }

    private enum Event: Sendable {
        case call(samples: Int, text: String, ms: Double, end: ContinuousClock.Instant)
        case partial(PartialTranscript)
        case emit(String, at: ContinuousClock.Instant)
    }

    private struct Recorder: Transcribing {
        let inner: any Transcribing
        let log: OSAllocatedUnfairLock<[Event]>
        func transcribe(_ samples: [Float]) async throws -> String {
            let t0 = ContinuousClock.now
            let text = try await inner.transcribe(samples)
            let ms = Double(t0.duration(to: .now) / .microseconds(1)) / 1000
            log.withLock { $0.append(.call(samples: samples.count, text: text, ms: ms, end: .now)) }
            return text
        }
    }

    /// `samples` are 16 kHz mono; trailing silence is appended here so the full speechEnd can fire. `mode` is the merge
    /// buffer's. `realTime` false feeds the audio as fast as it is processed (endpoint times stay in audio time; the merge
    /// window then never runs out inside a file). `trueEnd` (seconds) replaces the RMS estimate of the end of speech.
    /// `frontmost` is the front app's bundle ID, for pack phrases. `endOfTurn`: the end-of-utterance model, fed as the
    /// app feeds it (NH-228); reset here before the file.
    public static func run(samples original: [Float], config: AppConfig, transcriber: any Transcribing,
                           mode: Mode = .command, realTime: Bool = true, trueEnd knownEnd: Double? = nil,
                           known: KnownTargets = .none, frontmost: String? = nil,
                           endOfTurn: (any EndOfTurnDetecting)? = nil,
                           rescore: VoicePipeline.Rescore? = nil) async throws -> Report {
        var samples = original
        var trueEnd = 0
        var w = 0
        while w + 320 <= samples.count {
            var e: Float = 0
            for v in samples[w..<w + 320] { e += v * v }
            if (e / 320).squareRoot() > 0.005 { trueEnd = w + 320 }
            w += 320
        }
        let trueEndSec = knownEnd ?? Double(trueEnd) / 16000
        samples += [Float](repeating: 0, count: 24_000 + config.silenceMs * 16)

        let grammar = CommandGrammar(config: config.grammarConfig)
        let attention = config.attentionGate
        let log = OSAllocatedUnfairLock<[Event]>(initialState: [])
        let policy = {
            var policy = EndpointPolicy(grammar: grammar, attention: attention, macros: config.macros)
            policy.optionalContinuations = config.partialTranscripts
            return policy
        }()
        let merge = MergeBuffer(
            merger: UtteranceMerger(windowMs: config.mergeWindowMs, unfinishedWindowMs: config.mergeWindowUnfinishedMs,
                                    completeWindowMs: config.mergeWindowCompleteMs),
            gate: attention,
            isComplete: { VoicePipeline.isComplete($0, mode: $1, grammar: grammar, macros: config.macros, attention: attention,
                                                   frontmost: frontmost) },
            wait: { policy.wait(for: $0, mode: $1, frontmost: frontmost, known: known) },
            heldForSafety: { policy.isHeldForSafety($0, mode: $1, frontmost: frontmost) },
            optional: { policy.takesOptionalContinuation($0, mode: $1, frontmost: frontmost) },
            endOfTurn: { policy.closesOnEndOfTurn($0, mode: $1, frontmost: frontmost) },
            onHold: { _ in },
            emit: { text, _ in log.withLock { $0.append(.emit(text, at: .now)) } })
        await merge.set(mode: mode)
        let vad = try await VoiceActivity(silenceMs: config.silenceMs, earlySilenceMs: config.earlySilenceMs)

        let jobs = PipelineQueue<VoicePipeline.ASRJob>(capacity: realTime ? 4 : 10_000)
        let recorder = Recorder(inner: transcriber, log: log)
        let cadence = OSAllocatedUnfairLock(initialState: PartialCadence())
        let asr = Task {
            await VoicePipeline.runASR(jobs, transcriber: recorder, merge: merge, vocabulary: config.vocabulary, attention: attention,
                                       cadence: cadence, partials: config.partialTranscripts, rescore: rescore, onPartial: { partial, _ in log.withLock { $0.append(.partial(partial)) } })
        }

        var front = SpeechFrontEnd(vad: vad, merge: merge, partials: config.partialTranscripts, shortPauseMs: config.shortPauseMs,
                                   cadence: cadence)
        await endOfTurn?.reset()
        var turns = EndOfTurnFeed(detector: config.partialTranscripts ? endOfTurn : nil, silenceMs: config.silenceMs,
                                  wantsPass: { await merge.wantsPausePass })
        let piece = config.partialTranscripts ? 1024 : SpeechFrontEnd.vadChunk
        // Every pass over an open segment (partial, pause, early), by its sample count: where in the audio it was asked for.
        var openPasses: [(kind: VoicePipeline.ASRJob.Kind, id: Int, samples: Int, chunkEnd: Double)] = []
        var fullSegment: UtteranceSegment?
        var fullChunkEnd: Double?
        var closedSegments: [(segment: UtteranceSegment, chunkEnd: Double)] = []
        let start = ContinuousClock.now
        var i = 0
        while i + piece <= samples.count {
            let chunk = Array(samples[i..<i + piece])
            let chunkEnd = Double(i + piece) / 16000
            // The piece "arrives" when its audio has been spoken, as from the microphone.
            let due = start + .milliseconds(Int(chunkEnd * 1000))
            if realTime, due > .now { try await Task.sleep(until: due, clock: .continuous) }
            var step = await front.feed(chunk)
            step.jobs = await turns.step(step.jobs, piece: chunk)
            if let segment = step.closed {
                fullSegment = segment
                fullChunkEnd = chunkEnd
                closedSegments.append((segment, chunkEnd))
            }
            for job in step.jobs {
                if job.kind != .full, job.kind != .abandoned {
                    openPasses.append((job.kind, job.segment.id, job.segment.samples.count, chunkEnd))
                }
                jobs.push(job, VoicePipeline.queuePriority(job.kind, realTime: realTime))
            }
            i += piece
        }
        jobs.finish()
        await asr.value
        // A transcript still held in the merge window (the last pass heard words and nothing released them yet) is
        // released when its window runs out: wait for that, up to the longest window.
        let deadline = ContinuousClock.now + .milliseconds(config.mergeWindowUnfinishedMs + 250)
        while ContinuousClock.now < deadline, log.withLock({ events -> Bool in
            // The last pass that heard words, with no release after it.
            guard let i = events.lastIndex(where: { if case .call(_, let text, _, _) = $0 { return !text.isEmpty }; return false })
            else { return false }
            return !events[(i + 1)...].contains { if case .emit = $0 { return true }; return false }
        }) { try await Task.sleep(for: .milliseconds(10)) }
        await merge.reset()
        let events = log.withLock { $0 }

        // Each pass over an open segment is the next call with its sample count (a skipped pass made no call). A pause
        // or early pass was accepted when the next event that is not a partial is an emit.
        var earlyText: String?
        var accepted = false
        var earlyReady: Double?
        var fastStop: Double?
        var heard: [(partial: PartialTranscript, atMs: Double)] = []
        // Every close the pipeline acted on: the accepted early passes and the full passes that transcribed audio.
        var closes: [(kind: CloseKind, chunkEnd: Double, text: String, ms: Double)] = []
        var usedByEarly: [Int: Int] = [:]   // segment id -> samples an accepted early close already used
        var heldEarly: [Int: (samples: Int, text: String)] = [:]   // segment id -> an early pass held only for safety
        let taskRunning = StopFastPath.State(mode: mode, taskRunning: true, speaking: false)
        var cursor = 0
        for pass in openPasses {
            guard let idx = events[cursor...].firstIndex(where: { if case .call(let n, _, _, _) = $0 { return n == pass.samples }; return false }),
                  case .call(_, let text, let ms, _) = events[idx] else { continue }
            cursor = idx + 1
            if idx + 1 < events.count, case .partial(let partial) = events[idx + 1] {
                heard.append((partial, (pass.chunkEnd - trueEndSec) * 1000 + ms))
            }
            let next = events[(idx + 1)...].first { if case .partial = $0 { return false }; return true }
            if fastStop == nil, idx + 1 < events.count, case .partial(let partial) = events[idx + 1],
               StopFastPath.shouldStop(partial, state: taskRunning, attention: attention) {
                fastStop = (pass.chunkEnd - trueEndSec) * 1000 + ms
            }
            guard pass.kind != .partial else { continue }
            // A held command's words are released at the full close with no new decode, so its release also follows
            // the early pass, and any pause pass after it (the end-of-utterance model's): it was taken at neither.
            let heldForSafety = policy.isHeldForSafety(text, mode: mode, frontmost: frontmost)
            let took: Bool
            if let next, case .emit = next, !heldForSafety { took = true } else { took = false }
            if earlyText == nil || (took && !accepted) { earlyText = text }
            if took && !accepted {
                accepted = true
                earlyReady = (pass.chunkEnd - trueEndSec) * 1000 + ms
            }
            if took {
                usedByEarly[pass.id] = pass.samples
                closes.append((.early, pass.chunkEnd, text, ms))
            } else if heldForSafety, pass.kind == .early {
                heldEarly[pass.id] = (pass.samples, text)
            }
        }
        // A full pass transcribed what the early close left (all of the segment when none was accepted). Early passes
        // see fewer samples than the full segment, so the last call with that count is the full pass.
        for (segment, chunkEnd) in closedSegments {
            // As `EarlyCloseLedger`: voice after a close counts from the next chunk.
            let end = segment.samples.count
            let count: Int
            if let used = usedByEarly[segment.id] {
                guard segment.voicedEnd > (used + 4095) / 4096 * 4096 else { continue }
                count = end - used
            } else {
                count = end
            }
            // A held command with no voice after its early pass acts on that pass's words, with no new decode.
            if let h = heldEarly[segment.id], segment.voicedEnd <= (h.samples + 4095) / 4096 * 4096 {
                closes.append((.full, chunkEnd, h.text, 0))
                continue
            }
            guard let idx = events.lastIndex(where: { if case .call(let n, _, _, _) = $0 { return n == count }; return false }),
                  case .call(_, let text, let ms, _) = events[idx], !text.isEmpty else { continue }   // the app abandons an empty pass
            closes.append((.full, chunkEnd, text, ms))
        }
        let measured = closes.max { $0.chunkEnd < $1.chunkEnd }

        // The reference: what the full pass hears on the whole utterance, whether or not an early close used it.
        var fullText: String?
        var fullReady: Double?
        if let seg = fullSegment, let chunkEnd = fullChunkEnd {
            let t0 = ContinuousClock.now
            fullText = try await transcriber.transcribe(seg.samples)
            let ms = Double(t0.duration(to: .now) / .microseconds(1)) / 1000
            fullReady = (chunkEnd - trueEndSec) * 1000 + ms
        }

        func actions(_ text: String) -> [Action]? {
            var phrase = text
            if case .addressed(let rest) = attention.check(text) { phrase = rest }
            return grammar.parse(phrase)
        }
        var same: Bool?
        if let e = earlyText, let f = fullText {
            same = attention.isStop(e) || attention.isStop(f)
                ? attention.isStop(e) && attention.isStop(f)
                : actions(e) == actions(f)
        }
        let emitted = events.compactMap { event -> String? in if case .emit(let t, _) = event { return t }; return nil }
        // The last release, and the transcription that finished before it.
        var holdMs: Double?
        if let i = events.lastIndex(where: { if case .emit = $0 { return true }; return false }), case .emit(_, let at) = events[i],
           let j = events[..<i].lastIndex(where: { if case .call = $0 { return true }; return false }),
           case .call(_, _, _, let end) = events[j] {
            holdMs = Double(end.duration(to: at) / .microseconds(1)) / 1000
        }
        let asrTotal = events.reduce(0.0) { sum, event in if case .call(_, _, let ms, _) = event { return sum + ms }; return sum }
        var report = Report(trueEnd: trueEndSec, earlyFired: openPasses.filter { $0.kind != .partial }.count, earlyText: earlyText, earlyAccepted: accepted,
                      fullText: fullText, sameAction: same, earlyReadyMs: earlyReady, fullReadyMs: fullReady, emitted: emitted,
                      closedBy: measured?.kind, speechEndLagMs: measured.map { ($0.chunkEnd - trueEndSec) * 1000 },
                      asrMs: measured?.ms, actedText: emitted.last ?? measured?.text, utterances: closedSegments.count)
        report.holdMs = holdMs
        report.asrTotalMs = asrTotal
        report.audioSeconds = Double(original.count) / 16000
        report.fastStopMs = fastStop
        report.partials = heard
        report.cutOff = emitted.count > 1 || closes.contains { $0.kind == .early && $0.chunkEnd < trueEndSec }
        return report
    }
}
