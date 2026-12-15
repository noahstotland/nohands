import AVFoundation
import FluidAudio
import Foundation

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

/// Feeds the end-of-utterance detector from the recognizer jobs of the audio stage (`SpeechFrontEnd`), so the app and
/// the bench judge the same audio. A job's segment holds its utterance from the start, so the detector hears each open
/// utterance once, from its first word, and nothing between utterances (no cost while nobody speaks). A closed or
/// abandoned utterance resets it. `pause` and `early` jobs are tagged with what it says at that point of the audio;
/// with no detector nothing is fed or tagged.
struct EndOfTurnFeed {
    let detector: (any EndOfTurnDetecting)?
    private var segment: Int?
    private var fed = 0
    private var ended = false

    init(detector: (any EndOfTurnDetecting)?) { self.detector = detector }

    mutating func tag(_ jobs: [VoicePipeline.ASRJob]) async -> [VoicePipeline.ASRJob] {
        guard let detector else { return jobs }
        var out = jobs
        for i in out.indices {
            let job = out[i]
            switch job.kind {
            case .full, .abandoned:
                if segment != nil { await detector.reset() }
                segment = nil
                fed = 0
                ended = false
            case .partial, .pause, .early:
                if job.segment.id != segment {
                    if segment != nil { await detector.reset() }
                    segment = job.segment.id
                    fed = 0
                    ended = false
                }
                let samples = job.segment.samples
                if samples.count > fed {
                    ended = await detector.feed(Array(samples[fed...]))
                    fed = samples.count
                }
                if job.kind != .partial { out[i].endOfTurn = ended }
            }
        }
        return out
    }
}
