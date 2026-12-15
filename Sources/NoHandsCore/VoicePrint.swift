import Foundation

/// The enrolled voice (NH-220): the mean of the unit-length speaker embeddings of a few spoken phrases, scaled back to
/// unit length. Numbers only: no audio and no words are kept. Read back only when every check passes, so a damaged or
/// hand-edited file turns verification off instead of rejecting the user.
public struct VoicePrint: Equatable, Sendable {
    /// Numbers per embedding (FluidAudio's CAM++ model).
    public static let dimension = 192
    /// The embedding model the numbers come from; a print from another model is not comparable and is not read.
    public static let model = "campplus-v2"
    static let version = 1
    /// The largest voice print file that is read; a real one is a few KB.
    public static let maxBytes = 64 * 1024

    /// Unit length, `dimension` numbers.
    public let vector: [Float]
    /// How many phrases were averaged.
    public let phrases: Int

    /// The mean of `embeddings`, each scaled to unit length first. Nil when there are none, or any has the wrong size,
    /// a value that is not finite, or no length.
    public init?(embeddings: [[Float]]) {
        guard !embeddings.isEmpty, embeddings.count <= 100 else { return nil }
        var sum = [Float](repeating: 0, count: Self.dimension)
        for e in embeddings {
            guard let unit = Self.unit(e) else { return nil }
            for i in sum.indices { sum[i] += unit[i] }
        }
        guard let mean = Self.unit(sum) else { return nil }
        vector = mean
        phrases = embeddings.count
    }

    /// Cosine similarity between this voice and `embedding` (1 is the same direction), or nil when the embedding has the
    /// wrong size, a value that is not finite, or no length.
    public func score(_ embedding: [Float]) -> Float? {
        guard let unit = Self.unit(embedding) else { return nil }
        return zip(vector, unit).reduce(0) { $0 + $1.0 * $1.1 }
    }

    // MARK: - file

    private struct Stored: Codable {
        var version: Int
        var model: String
        var phrases: Int
        var vector: [Float]
    }

    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // A finite unit vector always encodes.
        return (try? encoder.encode(Stored(version: Self.version, model: Self.model, phrases: phrases, vector: vector))) ?? Data()
    }

    /// The print in `data`, or nil unless it is this version and model, has 1 to 100 phrases and exactly `dimension`
    /// finite numbers whose length is close to 1 (it is scaled back to exactly 1). Never throws: anything else is no print.
    public static func decode(_ data: Data?) -> VoicePrint? {
        guard let data, data.count <= maxBytes,
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.version == version, stored.model == model, (1...100).contains(stored.phrases),
              stored.vector.count == dimension, stored.vector.allSatisfy(\.isFinite) else { return nil }
        let length = sqrt(stored.vector.reduce(0) { $0 + $1 * $1 })
        guard (0.9...1.1).contains(length), let unit = unit(stored.vector) else { return nil }
        return VoicePrint(vector: unit, phrases: stored.phrases)
    }

    private init(vector: [Float], phrases: Int) {
        self.vector = vector
        self.phrases = phrases
    }

    /// `v` scaled to unit length; nil for the wrong size, a value that is not finite, or (almost) no length.
    static func unit(_ v: [Float]) -> [Float]? {
        guard v.count == dimension, v.allSatisfy(\.isFinite) else { return nil }
        let length = sqrt(v.reduce(0) { $0 + $1 * $1 })
        guard length.isFinite, length > 1e-6 else { return nil }
        return v.map { $0 / length }
    }

    /// Cosine similarity of two embeddings of `dimension` numbers; nil when either is not usable.
    public static func cosine(_ a: [Float], _ b: [Float]) -> Float? {
        guard let a = unit(a), let b = unit(b) else { return nil }
        return zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }
}

/// How much of a 16 kHz clip is speech, judged by loudness in 20 ms windows. Used for an utterance's length (speaker
/// scores from short speech are unreliable) and to trim enrollment clips.
public enum SpeechSpan {
    static let window = 320          // 20 ms
    static let loudRMS: Float = 0.01

    /// Seconds of 20 ms windows louder than the speech level.
    public static func voicedSeconds(_ samples: [Float]) -> Double {
        Double(loudWindows(samples).count) * Double(window) / 16_000
    }

    /// From the first loud window to the last, with 100 ms either side; empty when nothing is loud.
    public static func trimmed(_ samples: [Float]) -> [Float] {
        let loud = loudWindows(samples)
        guard let first = loud.first, let last = loud.last else { return [] }
        let pad = 1_600
        return Array(samples[max(0, first * window - pad)..<min(samples.count, (last + 1) * window + pad)])
    }

    private static func loudWindows(_ samples: [Float]) -> [Int] {
        stride(from: 0, to: samples.count / window, by: 1).filter { w in
            let slice = samples[(w * window)..<((w + 1) * window)]
            let rms = sqrt(slice.reduce(0) { $0 + $1 * $1 } / Float(window))
            return rms > loudRMS
        }
    }
}
