import Foundation

/// Which audio the serial ASR loop transcribes for early and full jobs. Remembers, per segment, how much audio an
/// accepted early close already used; what follows is the next utterance, and is skipped unless the VAD heard voice in it.
public struct EarlyCloseLedger: Sendable {
    private let maxEarlySamples: Int
    private var used: [Int: Int] = [:]      // segment id -> samples already acted on

    /// The VAD's chunk: `voicedEnd` moves in these steps.
    private let chunk: Int

    /// maxEarlySeconds: no grammar command is longer, and long speech must not pay for repeated early passes.
    public init(sampleRate: Int = 16_000, maxEarlySeconds: Int = 4, chunk: Int = 4096) {
        maxEarlySamples = sampleRate * maxEarlySeconds
        self.chunk = max(1, chunk)
    }

    /// Voice after a close counts from the next chunk boundary on: a close at a short pause can fall inside the chunk
    /// the VAD already called voiced for the words it closed on.
    private func voiced(_ segment: UtteranceSegment, after offset: Int) -> Bool {
        segment.voicedEnd > (offset + chunk - 1) / chunk * chunk
    }

    /// Record that the early text for `segment` was acted on.
    public mutating func recordEarlyClose(_ segment: UtteranceSegment) {
        used[segment.id] = segment.samples.count
    }

    /// The audio to try for an early pass, or nil to skip it.
    public func audio(forEarly segment: UtteranceSegment) -> [Float]? {
        let offset = used[segment.id] ?? 0
        guard voiced(segment, after: offset), let rest = remainder(of: segment), rest.count <= maxEarlySamples else { return nil }
        return rest
    }

    /// The audio for the full pass, or nil when an early close used everything voiced. Closes the segment. Ends one
    /// chunk after the last voiced one, as an early pass's audio does: the rest is the silence that closed the
    /// utterance, and decoding it can change the words ("Close window." heard as "Closed window.").
    public mutating func audio(forFull segment: UtteranceSegment) -> [Float]? {
        defer { used = used.filter { $0.key > segment.id } }
        let end = segment.voicedEnd > 0 ? min(segment.samples.count, segment.voicedEnd + chunk) : segment.samples.count
        return remainder(of: UtteranceSegment(id: segment.id, samples: Array(segment.samples[..<end]), voicedEnd: segment.voicedEnd))
    }

    private func remainder(of segment: UtteranceSegment) -> [Float]? {
        guard let offset = used[segment.id] else { return segment.samples }
        guard voiced(segment, after: offset), offset < segment.samples.count else { return nil }
        return Array(segment.samples[offset...])
    }
}
