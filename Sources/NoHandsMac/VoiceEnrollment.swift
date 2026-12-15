import Foundation
import NoHandsCore
import os

/// Voice enrollment (NH-220), shared by the menu item and `nohands-cli enroll`: the user reads a few phrases, each clip
/// is trimmed to its speech, embedded, and the mean becomes the voice print. The audio stays in memory and is dropped
/// when the print is made.
public enum VoiceEnrollment {
    /// What the user reads: everyday commands of different lengths and sounds, about two seconds each.
    public static let phrases = [
        "open safari and go to the news",
        "scroll down a little bit more",
        "type see you at the meeting tomorrow",
        "switch to the next tab please",
        "what is the weather like today",
    ]
    /// How long the menu records each phrase.
    public static let clipSeconds: Double = 4
    /// A clip with less speech than this is not used.
    public static let minSpeechSeconds: Double = 0.8
    /// Fewer usable clips than this and no print is made.
    public static let minClips = 3

    public enum Failure: Error, Equatable, LocalizedError {
        case tooFewClips(usable: Int)
        case embeddingFailed

        public var errorDescription: String? {
            switch self {
            case .tooFewClips(let n): "only \(n) of the phrases had enough speech; read each one aloud and try again"
            case .embeddingFailed: "the voice model could not read the recordings"
            }
        }
    }

    /// The print from `clips` (16 kHz mono): each is trimmed to its speech, clips under `minSpeechSeconds` are skipped,
    /// and at least `minClips` must remain.
    public static func voicePrint(from clips: [[Float]], embedder: any SpeakerEmbedding) async throws -> VoicePrint {
        let usable = clips.map(SpeechSpan.trimmed).filter { SpeechSpan.voicedSeconds($0) >= minSpeechSeconds }
        guard usable.count >= minClips else { throw Failure.tooFewClips(usable: usable.count) }
        var embeddings: [[Float]] = []
        for clip in usable { embeddings.append(try await embedder.embed(clip)) }
        guard let print = VoicePrint(embeddings: embeddings) else { throw Failure.embeddingFailed }
        return print
    }

    /// Records `seconds` of microphone audio (no echo cancellation: the room as the pipeline hears it without playback).
    /// `onStart` runs once the microphone is running. Needs the Microphone permission.
    @MainActor public static func record(seconds: Double, onStart: @MainActor () -> Void = {}) async throws -> [Float] {
        let buffer = OSAllocatedUnfairLock<[Float]>(initialState: [])
        let mic = try MicrophoneCapture(echoCancellation: false)
        try mic.start { chunk in buffer.withLock { $0 += chunk } }
        defer { mic.stop() }
        onStart()
        try await Task.sleep(for: .seconds(seconds))
        return buffer.withLock { $0 }
    }
}
