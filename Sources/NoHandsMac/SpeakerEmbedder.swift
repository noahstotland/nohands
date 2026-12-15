import FluidAudio
import Foundation

/// Turns 16 kHz mono speech into a speaker embedding (a list of numbers that is close for the same voice).
public protocol SpeakerEmbedding: Sendable {
    func embed(_ samples: [Float]) async throws -> [Float]
}

/// FluidAudio's CAM++ model (192 numbers per clip, on-device). Loaded on the first clip; the first load downloads the
/// model (about 30 MB) into FluidAudio's models folder, like the speech model. Nothing is ever sent anywhere else.
public actor SpeakerEmbedder: SpeakerEmbedding {
    private var model: CampPlusEmbedder?
    private var loading: Task<CampPlusEmbedder, Error>?

    public init() {}

    /// Loads the model now (downloading it if needed) so the first clip is not slow.
    public func load() async throws {
        _ = try await loaded()
    }

    public func embed(_ samples: [Float]) async throws -> [Float] {
        try await loaded().embed(audio: samples)
    }

    private func loaded() async throws -> CampPlusEmbedder {
        if let model { return model }
        let task = loading ?? Task { try await CampPlusEmbedder.load() }
        loading = task
        do {
            let ready = try await task.value
            model = ready
            return ready
        } catch {
            loading = nil   // a failed download is tried again on the next clip
            throw error
        }
    }
}
