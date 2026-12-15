import Foundation

/// The `taskLoop` config key (NH-206).
public enum TaskLoop: String, Codable, Sendable, CaseIterable { case auto, conversation, classic }

/// Which loop runs a task: the conversation loop (one growing conversation with tools) or the classic one (one
/// structured-output request per step).
public enum LoopChooser {
    /// Malformed-request rejections in one app session after which every task stays on the classic loop.
    public static let maxRejections = 2

    /// The conversation loop needs the Claude backend, a resolver that can stream a conversation and a loop setting
    /// that allows it; the local backend always keeps the classic loop.
    public static func useConversation(loop: TaskLoop, backend: EffectiveBackend, hasTransport: Bool, rejections: Int) -> Bool {
        loop != .classic && backend == .claude && hasTransport && rejections < maxRejections
    }
}

/// What a failed conversation turn leads to (NH-206).
public enum ConversationFallback {
    public enum Verdict: Equatable, Sendable {
        /// Asked again under the NH-194 retry policy.
        case transient
        /// Sent again once with the pending turn's picture left out.
        case withoutPicture
        /// The task goes on in the classic loop from the current screen; `counts` adds to the session's rejections.
        case classic(counts: Bool)
        /// The task ends, as the classic loop would end it for the same error.
        case fail
    }

    /// 429 and 5xx are transient. A 400 or 413 about an image or the request's size is fixable by dropping the
    /// pending picture when there is one; without one it falls back without counting. Any other 400 is a request the
    /// API calls malformed: fall back, and count it. Anything else (401, 403, 404…) fails the task.
    public static func classify(status: Int, body: String, hadPicture: Bool) -> Verdict {
        if RetryPolicy.isTransient(.http(status)) { return .transient }
        guard status == 400 || status == 413 else { return .fail }
        let text = body.lowercased()
        let sizeOrImage = status == 413 || ["image", "too large", "too long", "exceed", "maximum"].contains { text.contains($0) }
        if sizeOrImage { return hadPicture ? .withoutPicture : .classic(counts: false) }
        return .classic(counts: true)
    }
}

/// Whether a step may carry a picture of the focused window (NH-206).
public enum ConversationPicture {
    public static let secureInput = "secure input is on"
    public static let passwordField = "a password field has focus"
    public static let surfaceOpen = "a menu or sheet is open"

    /// Why this screen gets no picture, or nil when it may get one. Secure input (a password prompt anywhere) and a
    /// focused secure text field are never captured; a single-window capture would leave an open menu or sheet out.
    public static func withheld(observation: ScreenObservation, secureInput: Bool) -> String? {
        if secureInput { return Self.secureInput }
        let password = observation.elements.contains {
            ($0.states.contains("secure") || $0.role.lowercased().contains("securetextfield")) && $0.states.contains("focused")
        }
        if password { return passwordField }
        if observation.surface != nil { return surfaceOpen }
        return nil
    }
}
