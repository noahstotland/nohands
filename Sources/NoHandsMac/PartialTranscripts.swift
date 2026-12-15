import Foundation
import NoHandsCore
import os

/// The audio stage before the recognizer, shared by `VoicePipeline` and `EndpointReplay` so the bench measures the live
/// path. Takes the microphone's pieces (1024 samples with partial transcripts on, 4096 without), hands the VAD whole
/// 4096-sample chunks, runs the assembler, and says which recognizer passes to run:
/// - `full` when the VAD closes an utterance, `early` at its early silence (both as before);
/// - `partial` while speech is active, when `PartialCadence` says one is due (not in sleep);
/// - `pause` once per quiet run when `PauseTracker` hears `shortPauseMs` of quiet (command mode only).
/// A partial or pause pass decodes the open segment plus the pieces not yet in a VAD chunk.
struct SpeechFrontEnd {
    static let vadChunk = 4096

    private let vad: VoiceActivity
    private let merge: MergeBuffer
    private let partials: Bool
    private let shortPauseMs: Int
    /// Written by the recognizer loop (decode times), read here.
    let cadence: OSAllocatedUnfairLock<PartialCadence>
    private var assembler = UtteranceAssembler()
    private var pending: [Float] = []
    private var pause = PauseTracker()
    private var voiceEnd: ContinuousClock.Instant?
    private var sinceLastPartial = 0        // samples
    private var pauseDecoded = false
    private var voiceHeard = false

    init(vad: VoiceActivity, merge: MergeBuffer, partials: Bool, shortPauseMs: Int,
         cadence: OSAllocatedUnfairLock<PartialCadence> = OSAllocatedUnfairLock(initialState: PartialCadence())) {
        self.vad = vad
        self.merge = merge
        self.partials = partials
        self.shortPauseMs = partials ? shortPauseMs : 0
        self.cadence = cadence
    }

    /// What one piece of audio produced: the passes to run, and the segment the VAD closed with it, if any.
    struct Step {
        var jobs: [VoicePipeline.ASRJob] = []
        var closed: UtteranceSegment?
    }

    mutating func feed(_ piece: [Float]) async -> Step {
        var step = Step()
        pause.feed(piece)
        pending += piece
        sinceLastPartial += piece.count
        while pending.count >= Self.vadChunk {
            let chunk = Array(pending.prefix(Self.vadChunk))
            pending.removeFirst(Self.vadChunk)
            await analyze(chunk, into: &step)
        }
        guard partials, let open = assembler.snapshot() else { return step }
        let segment = UtteranceSegment(id: open.id, samples: open.samples + pending, voicedEnd: open.voicedEnd)
        let quiet = pause.trailingQuietMs
        if quiet == 0 { pauseDecoded = false }   // speech again: the next pause gets its own pass
        // Voice or quiet, told to the merge buffer as it changes: a command held for an optional argument waits for the
        // words once voice is heard after it, or was already heard when it was accepted (NH-228).
        let heard = quiet == 0 && pause.usable
        if heard != voiceHeard {
            voiceHeard = heard
            await merge.voiceHeard(heard)
        }
        if shortPauseMs > 0, quiet >= shortPauseMs, pause.usable {
            if !pauseDecoded, await merge.wantsPausePass {
                pauseDecoded = true
                step.jobs.append(.init(kind: .pause, segment: segment, at: .now, voiceEnd: voiceEnd))
            }
        } else if !pauseDecoded, cadence.withLock({ $0 }).isDue(sinceLastMs: sinceLastPartial / 16), await merge.wantsPartials {
            sinceLastPartial = 0
            step.jobs.append(.init(kind: .partial, segment: segment, at: .now, voiceEnd: voiceEnd))
        }
        return step
    }

    private mutating func analyze(_ chunk: [Float], into step: inout Step) async {
        do {
            let result = try await vad.analyze(chunk)
            let ev = result.event
            if ev == .speechStart { await merge.speechStarted() }
            if result.voiced { voiceEnd = .now }
            if let segment = assembler.pushSegment(chunk, event: ev, voiced: result.voiced) {
                step.closed = segment
                step.jobs.append(.init(kind: .full, segment: segment, at: .now, voiceEnd: voiceEnd))
                closed()
            } else if ev == .speechEnd {
                // Too short to transcribe: told to the merge buffer by the recognizer loop, after the passes still
                // queued for this speech, so a late partial cannot reopen its row.
                step.jobs.append(.init(kind: .abandoned, segment: UtteranceSegment(id: -1, samples: [], voicedEnd: 0), at: .now,
                                       voiceEnd: voiceEnd))
                closed()
            } else if ev == .earlySilence, await merge.wantsEarlyPass, let segment = assembler.snapshot() {
                step.jobs.append(.init(kind: .early, segment: segment, at: .now, voiceEnd: voiceEnd))
            }
        } catch {
            PipelineLog.error("vad error (state reset)", detail: "\(error)")
            await vad.reset()
            assembler.reset()
            closed()
        }
    }

    private mutating func closed() {
        pause.reset()
        pauseDecoded = false
        sinceLastPartial = 0
    }
}

/// A queue between pipeline stages with `BoundedQueue`'s drop policy: a stop is never dropped, a partial replaces the
/// queued one, and `push` returns any other item it dropped so the caller can report it. One consumer.
final class PipelineQueue<Element: Sendable>: AsyncSequence, Sendable {
    typealias Failure = Never

    private struct State: Sendable {
        var queue: BoundedQueue<Element>
        var waiter: CheckedContinuation<Element?, Never>?
        var finished = false
    }
    private let state: OSAllocatedUnfairLock<State>

    init(capacity: Int, hardLimit: Int? = nil) {
        state = OSAllocatedUnfairLock(initialState: State(queue: BoundedQueue(capacity: capacity, hardLimit: hardLimit)))
    }

    /// Queues `element` (or hands it straight to a waiting consumer) and returns the items it pushed out.
    @discardableResult
    func push(_ element: Element, _ priority: BoundedQueue<Element>.Priority) -> [Element] {
        let (waiter, dropped) = state.withLock { s -> (CheckedContinuation<Element?, Never>?, [Element]) in
            if s.finished { return (nil, []) }
            if let w = s.waiter {
                s.waiter = nil
                return (w, [])
            }
            return (nil, s.queue.push(element, priority))
        }
        waiter?.resume(returning: element)
        return dropped
    }

    /// No more items: the consumer gets what is queued, then the end.
    func finish() {
        let waiter = state.withLock { s -> CheckedContinuation<Element?, Never>? in
            s.finished = true
            defer { s.waiter = nil }
            return s.queue.count == 0 ? s.waiter : nil
        }
        waiter?.resume(returning: nil)
    }

    func next() async -> Element? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Element?, Never>) in
                let now = state.withLock { s -> Element?? in
                    if let e = s.queue.popFirst() { return .some(e) }
                    if s.finished || Task.isCancelled { return .some(nil) }
                    s.waiter = c
                    return nil
                }
                if let now { c.resume(returning: now) }
            }
        } onCancel: {
            let waiter = state.withLock { s -> CheckedContinuation<Element?, Never>? in
                defer { s.waiter = nil }
                return s.waiter
            }
            waiter?.resume(returning: nil)
        }
    }

    struct Iterator: AsyncIteratorProtocol {
        typealias Failure = Never
        let queue: PipelineQueue
        func next() async -> Element? { await queue.next() }
    }

    func makeAsyncIterator() -> Iterator { Iterator(queue: self) }
}
