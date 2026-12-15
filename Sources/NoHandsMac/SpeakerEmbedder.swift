import FluidAudio
import Foundation

/// Turns 16 kHz mono speech into a speaker embedding (a list of numbers that is close for the same voice).
public protocol SpeakerEmbedding: Sendable {
    /// Waits for the model if needed (enrollment).
    func embed(_ samples: [Float]) async throws -> [Float]
    /// Nil at once while the model is not loaded (loading goes on in the background): the speech path never waits on a
    /// load or a download.
    func embedIfReady(_ samples: [Float]) async throws -> [Float]?
}

extension SpeakerEmbedding {
    public func embedIfReady(_ samples: [Float]) async throws -> [Float]? { try await embed(samples) }
}

/// FluidAudio's CAM++ model (192 numbers per clip, on-device). The first load downloads the model (28 MB) into
/// FluidAudio's models folder, like the speech model. After a failed load, `embedIfReady` waits `retryAfter` before it
/// tries again.
public actor SpeakerEmbedder: SpeakerEmbedding {
    private var model: CampPlusEmbedder?
    private var loading: Task<CampPlusEmbedder, Error>?
    private var failedAt: ContinuousClock.Instant?
    static let retryAfter: Duration = .seconds(600)

    public init() {}

    /// Loads the model now (downloading it if needed).
    public func load() async throws {
        _ = try await loaded()
    }

    public func embed(_ samples: [Float]) async throws -> [Float] {
        try await loaded().embed(audio: samples)
    }

    public func embedIfReady(_ samples: [Float]) async throws -> [Float]? {
        if let model { return try await model.embed(audio: samples) }
        if loading == nil, failedAt.map({ $0.duration(to: .now) >= Self.retryAfter }) ?? true {
            loading = Task { try await CampPlusEmbedder.load() }
            Task { _ = try? await self.loaded() }
        }
        return nil
    }

    private func loaded() async throws -> CampPlusEmbedder {
        if let model { return model }
        let task = loading ?? Task { try await CampPlusEmbedder.load() }
        loading = task
        do {
            let ready = try await task.value
            model = ready
            loading = nil
            return ready
        } catch {
            loading = nil
            failedAt = .now
            throw error
        }
    }
}
