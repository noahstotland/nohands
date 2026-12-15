import Testing
import Foundation
@testable import NoHandsCore

@Test func theConversationLoopNeedsClaudeATransportAndFewRejections() {
    let table: [(TaskLoop, EffectiveBackend, Bool, Int, Bool)] = [
        (.auto, .claude, true, 0, true),
        (.conversation, .claude, true, 1, true),
        (.auto, .claude, true, 2, false),        // two malformed requests this session
        (.classic, .claude, true, 0, false),
        (.auto, .local, true, 0, false),         // the local backend keeps the classic loop
        (.conversation, .local, true, 0, false),
        (.auto, .claude, false, 0, false),       // a resolver that cannot stream a conversation
    ]
    for (loop, backend, transport, rejections, want) in table {
        #expect(LoopChooser.useConversation(loop: loop, backend: backend, hasTransport: transport, rejections: rejections) == want,
                "\(loop) \(backend) \(transport) \(rejections)")
    }
}

@Test func failedTurnsRetryDropThePictureFallBackOrFail() {
    typealias V = ConversationFallback.Verdict
    let table: [(Int, String, Bool, V)] = [
        (529, "", true, .transient), (429, "", false, .transient), (500, "", false, .transient),
        (400, "messages.3.content.2.image: image exceeds 5 MB", true, .withoutPicture),
        (413, "request too large", true, .withoutPicture),
        (400, "prompt is too long", false, .classic(counts: false)),
        (400, "tools.0.eager_input_streaming: Extra inputs are not permitted", false, .classic(counts: true)),
        (400, "invalid_request_error", true, .classic(counts: true)),
        (401, "invalid x-api-key", false, .fail), (404, "model not found", false, .fail),
    ]
    for (status, body, picture, want) in table {
        #expect(ConversationFallback.classify(status: status, body: body, hadPicture: picture) == want, "\(status) \(body)")
    }
}

@Test func noPictureUnderSecureInputAPasswordFieldOrAnOpenMenu() {
    func screen(_ elements: [ObservedElement] = [], surface: String? = nil) -> ScreenObservation {
        var o = ScreenObservation(app: "Safari", mode: .command, elements: elements)
        o.surface = surface
        return o
    }
    // The native walk keeps the role (`textfield`) and marks the secure subrole as a state.
    let password = ObservedElement(number: 1, role: "textfield", title: "Password", states: ["focused", "secure"])
    let unfocused = ObservedElement(number: 1, role: "textfield", title: "Password", states: ["secure"])
    let table: [(ScreenObservation, Bool, String?)] = [
        (screen(), false, nil),
        (screen(), true, ConversationPicture.secureInput),
        (screen([password]), false, ConversationPicture.passwordField),
        (screen([unfocused]), false, nil),
        (screen(surface: "menu"), false, ConversationPicture.surfaceOpen),
    ]
    for (o, secure, want) in table { #expect(ConversationPicture.withheld(observation: o, secureInput: secure) == want, "\(want ?? "nil")") }
}
