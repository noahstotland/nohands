import Testing
import Foundation
@testable import NoHandsCore

// NH-220: the speaker accept rule. Thresholds: accept 0.5, short 0.4 under 1 s, confident 0.55, own voice 0.5.

@Test func speakerVerdictTable() {
    let t = SpeakerThresholds(accept: 0.5, short: 0.4, confident: 0.55, ownVoice: 0.5, shortSeconds: 1)
    // (score, own voice score, seconds, class, verdict)
    let table: [(Float?, Float?, Double, SpeakerCommandClass, SpeakerVerdict)] = [
        (0.0, nil, 0.4, .stop, .stop), (nil, 0.9, 2, .stop, .stop),                  // a stop from any voice, never scored
        (0.6, nil, 2, .ordinary, .accept), (0.45, nil, 2, .ordinary, .drop(.otherVoice)),
        (0.45, nil, 0.7, .ordinary, .accept), (0.35, nil, 0.7, .ordinary, .drop(.otherVoice)),   // short: lower bar
        (0.52, nil, 2, .guarded, .drop(.otherVoice)), (0.45, nil, 0.6, .guarded, .drop(.otherVoice)),
        (0.6, nil, 0.6, .guarded, .accept),                                           // guarded: confident at any length
        (0.3, 0.8, 2, .ordinary, .drop(.ownVoice)), (0.9, 0.7, 2, .ordinary, .accept),   // own voice only when closer
        (0.6, 0.45, 2, .ordinary, .accept),
        (nil, nil, 2, .guarded, .accept),                                             // no score: never reject the user
    ]
    for (score, own, seconds, kind, expected) in table {
        #expect(SpeakerRule.verdict(score: score, ownVoiceScore: own, seconds: seconds, kind: kind, thresholds: t) == expected,
                "\(String(describing: score)) \(String(describing: own)) \(seconds) \(kind)")
    }
}

@Test func stopPassesFromAnyVoice() {
    let grammar = CommandGrammar()
    for phrase in ["stop", "cancel", "never mind"] {
        let kind = SpeakerRule.commandClass(phrase, mode: .command, grammar: grammar)
        for score: Float? in [nil, -1, 0, 0.2] {
            #expect(SpeakerRule.verdict(score: score, ownVoiceScore: 1, seconds: 0.3, kind: kind) == .stop, "\(phrase)")
        }
    }
}

@Test func speakerCommandClassTable() throws {
    let grammar = CommandGrammar()
    let macros = try JSONDecoder().decode(Macros.self, from: Data(#"{"wrap up": ["save", "quit app"], "tidy": ["scroll down"]}"#.utf8))
    let table: [(String, Mode, SpeakerCommandClass)] = [
        ("stop", .command, .stop), ("stop", .dictation, .stop),
        ("close tab", .command, .guarded), ("quit app", .command, .guarded), ("lock screen", .command, .guarded),
        ("delete the last sentence", .command, .guarded), ("press enter", .command, .guarded),
        ("scroll down", .command, .ordinary), ("type delete everything", .command, .ordinary),   // typed words don't count
        ("new tab", .command, .ordinary), ("what's the weather in paris", .command, .ordinary),
        ("scratch that", .dictation, .guarded), ("delete the old files", .dictation, .guarded),
        ("go to the end of the line", .dictation, .ordinary), ("dear sam, close the door", .dictation, .ordinary),
        ("close tab", .sleep, .ordinary), ("wrap up", .command, .guarded), ("tidy", .command, .ordinary),   // a macro by its steps
    ]
    for (text, mode, expected) in table {
        #expect(SpeakerRule.commandClass(text, mode: mode, grammar: grammar, macros: macros) == expected, "\(text) in \(mode)")
    }
}

@Test func speakingWindowTable() {
    let now = ContinuousClock.now
    let playing = SpokenLine(text: "done", start: now - .seconds(2))
    let ended = SpokenLine(text: "done", start: now - .seconds(3), end: now - .seconds(2))
    // (utterance end, line, inside)
    let table: [(ContinuousClock.Instant, SpokenLine?, Bool)] = [
        (now, nil, false), (now, playing, true), (now - .seconds(3), playing, false),
        (now - .milliseconds(1500), ended, true), (now, ended, false),
    ]
    for (end, line, inside) in table {
        #expect(SpeakerRule.isSpeaking(at: end, spoken: line) == inside)
    }
}
