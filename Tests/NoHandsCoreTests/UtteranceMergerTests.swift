import Testing
@testable import NoHandsCore

@Test func unfinishedTranscriptsAreDetected() {
    #expect(UtteranceMerger.isUnfinished("click the"))
    #expect(UtteranceMerger.isUnfinished("Open"))
    #expect(UtteranceMerger.isUnfinished("scroll down and"))
    #expect(UtteranceMerger.isUnfinished("um"))
    #expect(UtteranceMerger.isUnfinished("Spell capital kilo nine"))   // spelling pauses: held for the longer window
    #expect(!UtteranceMerger.isUnfinished("click the back button"))
    #expect(!UtteranceMerger.isUnfinished("go back"))
    #expect(!UtteranceMerger.isUnfinished(""))
}

@Test func holdDependsOnCompletenessAndDangling() {
    let m = UtteranceMerger(windowMs: 500, unfinishedWindowMs: 1500, completeWindowMs: 600)
    let table: [(String, Bool, Int)] = [
        ("go back", true, 0), ("open the thing", false, 500), ("click the", false, 1500),
        // A complete command on a command word waits the short hold: it may be all there is ("click", "hide", "find").
        ("click", true, 600), ("Hide.", true, 600), ("find", true, 600), ("zoom", false, 1500),
        // On a function word, or spelling, the long hold stays: "delete the" parses, but the rest is still coming.
        ("delete the", true, 1500), ("scroll to", true, 1500), ("spell kilo click", true, 1500),
    ]
    for (said, complete, ms) in table { #expect(m.hold(for: said, isComplete: complete) == .milliseconds(ms), "\(said)") }
}

@Test func mergeJoinsWithOneSpace() {
    #expect(UtteranceMerger.merge("click the ", " back button") == "click the back button")
    #expect(UtteranceMerger.merge("", "x") == "x")
    #expect(UtteranceMerger.merge("x", "  ") == "x")
}

@Test func orderedSchemaPutsIntentBeforeActions() throws {
    let s = IntentSchema.orderedSchema.serialized
    let i = try #require(s.range(of: "\"intent\""))
    let a = try #require(s.range(of: "\"actions\""))
    #expect(i.lowerBound < a.lowerBound)
    #expect(s.contains(#""required":["intent","status","actions"]"#))
    #expect(OrderedJSON.string("a\"b\n").serialized == #""a\"b\n""#)
}

@Test func decoderIgnoresIntentField() throws {
    let a = try IntentDecoder.actions(fromPayloadText: #"{"intent":"Go back.","actions":[{"kind":"press_key","key":"left","modifiers":["command"]}]}"#)
    #expect(a.count == 1)
}
