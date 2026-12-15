import Foundation
import NoHandsCore
import os

/// The audio behind each transcript, for the speaker check (NH-220). The recognizer loop's pause, early and full jobs
/// are recorded by their instant, which is the `speechEnd` their transcript carries through the merge window, so the
/// pipeline can find the clip a transcript came from. Behind a lock: recorded off the main actor, taken on it.
final class SpeakerTap: Sendable {
    private struct Entry {
        var at: ContinuousClock.Instant
        var segment: Int
        var samples: [Float]
    }
    private struct State {
        var on = false
        var entries: [Entry] = []
        /// Per segment, how many samples a take already used (an early close followed by more speech in the same segment).
        var used: [Int: Int] = [:]
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    static let maxEntries = 32
    static let maxAge: Duration = .seconds(30)

    /// Off records nothing and forgets what it had.
    func set(on: Bool) {
        state.withLock { $0 = State(); $0.on = on }
    }

    func record(_ job: VoicePipeline.ASRJob) {
        guard job.kind != .partial else { return }   // a partial pass never becomes a transcript of its own
        record(at: job.at, segment: job.segment.id, samples: job.segment.samples)
    }

    func record(at: ContinuousClock.Instant, segment: Int, samples: [Float]) {
        state.withLock { s in
            guard s.on else { return }
            s.entries.append(Entry(at: at, segment: segment, samples: samples))
            s.entries.removeAll { $0.at.duration(to: at) > Self.maxAge }
            if s.entries.count > Self.maxEntries { s.entries.removeFirst(s.entries.count - Self.maxEntries) }
        }
    }

    /// The audio of the job recorded at `at`, from where the last take of its segment stopped; nil when there is none.
    /// That job and everything recorded before it are forgotten.
    func take(at: ContinuousClock.Instant?) -> [Float]? {
        guard let at else { return nil }
        return state.withLock { s in
            guard let entry = s.entries.first(where: { $0.at == at }) else { return nil }
            let from = min(s.used[entry.segment] ?? 0, entry.samples.count)
            s.used[entry.segment] = entry.samples.count
            s.entries.removeAll { $0.at <= at }
            let live = Set(s.entries.map(\.segment)).union([entry.segment])
            s.used = s.used.filter { live.contains($0.key) }
            return from < entry.samples.count ? Array(entry.samples[from...]) : nil
        }
    }
}

/// Scores finished utterances against the enrolled voice print and, while NoHands speaks, against its own voice
/// (NH-220). Exists only while a print is enrolled. Logs numbers only, never words.
@MainActor final class VoiceGate {
    /// The row's note for a dropped utterance.
    static let otherVoiceText = "another voice ignored"
    static let ownVoiceText = "own voice ignored"
    let print: VoicePrint
    let tap: SpeakerTap
    private let embedder: any SpeakerEmbedding
    private let thresholds: SpeakerThresholds
    /// NoHands' own voice, embedded once from the speaker's sample; started by `warmOwnVoice` when NoHands first speaks.
    /// Internal so tests can await it.
    private(set) var ownPrint: Task<[Float]?, Never>?
    /// Counts attempts at `ownPrint`, so a failed attempt clears only itself.
    private var ownPrintAttempt = 0

    init(print: VoicePrint, embedder: any SpeakerEmbedding, thresholds: SpeakerThresholds, tap: SpeakerTap) {
        self.print = print
        self.embedder = embedder
        self.thresholds = thresholds
        self.tap = tap
    }

    /// The verdict for the transcript that carries `trace`. A stop never waits on audio work; a clip that cannot be
    /// found or embedded is accepted.
    func verdict(for trace: LatencyTrace, kind: SpeakerCommandClass, speaker: (any FeedbackSpeaking)?) async -> SpeakerVerdict {
        let clip = tap.take(at: trace.speechEnd)
        // Before any await: the pipeline relies on a stop never suspending here, so the stop lane cannot open a second
        // `stopping` row while the consumer holds the stop's row (NH-231).
        if kind == .stop { return .stop }
        guard let clip else {
            PipelineLog.warning("speaker check: no audio for the utterance; accepted")
            return .accept
        }
        let seconds = SpeechSpan.voicedSeconds(clip)
        let embedding: [Float]
        do {
            guard let ready = try await embedder.embedIfReady(clip) else {
                PipelineLog.warning("speaker check: model not loaded yet; accepted")
                return .accept
            }
            embedding = ready
        } catch {
            PipelineLog.warning("speaker check failed; accepted", detail: "\(error)")
            return .accept
        }
        let score = print.score(embedding)
        var ownScore: Float?
        if let speaker, SpeakerRule.isSpeaking(at: trace.utteranceEnd ?? .now, spoken: speaker.current),
           let own = await ownVoice(speaker) {
            ownScore = VoicePrint.cosine(embedding, own)
        }
        let verdict = SpeakerRule.verdict(score: score, ownVoiceScore: ownScore, seconds: seconds, kind: kind,
                                          thresholds: thresholds)
        func f(_ v: Float?) -> String { v.map { String(format: "%.2f", $0) } ?? "-" }
        PipelineLog.info("speaker check: score \(f(score)) own \(f(ownScore)) speech \(String(format: "%.1f", seconds)) s "
                         + "\(kind) -> \(verdict)")
        return verdict
    }

    /// Starts making NoHands' own voice print, if not started: the pipeline calls it as NoHands starts a line, so the
    /// print is ready by the time its echo could be heard.
    func warmOwnVoice(_ speaker: any FeedbackSpeaking) {
        guard ownPrint == nil else { return }
        let embedder = self.embedder
        ownPrintAttempt += 1
        let attempt = ownPrintAttempt
        ownPrint = Task { @MainActor [weak self] in
            var made: [Float]?
            if let sample = await speaker.voiceSample() { made = try? await embedder.embedIfReady(sample) }
            // No sample or no model yet: tried again at the next need (the next line or check), not never (NH-231).
            if made == nil, let self, self.ownPrintAttempt == attempt { self.ownPrint = nil }
            return made
        }
    }

    private func ownVoice(_ speaker: any FeedbackSpeaking) async -> [Float]? {
        warmOwnVoice(speaker)
        return await ownPrint?.value
    }
}
