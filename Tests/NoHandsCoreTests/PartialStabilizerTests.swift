import Testing
@testable import NoHandsCore

@Test func stabilizerKeepsTheWordsTwoPartialsAgreeOn() {
    let table: [([String], String)] = [
        (["sto", "stop"], ""),                                   // a word cut mid-way is not stable
        (["stop", "Stop."], "Stop."),                            // compared normalized, kept as heard last
        (["scroll", "scroll down", "scroll down five"], "scroll down"),
        (["open the", "open safari"], "open"),
        (["go back"], ""),                                       // one partial agrees with nothing
    ]
    for (partials, stable) in table {
        var s = PartialStabilizer()
        let last = partials.map { s.update($0) }.last
        #expect(last?.stable == stable, "\(partials)")
    }
}

@Test func stopFastPathStopsOnlyARunningTaskOrSpeech() {
    // (partials, last one decoded at a pause, mode, task running, speaking, stops)
    let table: [([String], Bool, Mode, Bool, Bool, Bool)] = [
        (["stop", "stop"], false, .command, true, false, true),
        (["cancel", "Cancel."], false, .command, true, false, true),
        (["stop"], false, .command, true, false, false),         // not stable yet
        (["stop"], true, .command, true, false, true),           // at a pause the whole partial counts
        (["stop", "stop the music"], false, .command, true, false, false),
        (["stop", "stop the"], false, .command, true, false, false),        // "music" may follow
        (["stop it", "stop it"], false, .command, true, false, true),
        (["stop", "stop"], false, .command, false, true, true),  // NoHands is speaking
        (["stop", "stop"], false, .command, false, false, false), // idle: the normal path
        (["please stop", "please stop"], false, .dictation, true, true, false),  // dictated words
        (["stop", "stop"], true, .dictation, true, false, false),
        (["I said stop", "I said stop by"], false, .command, true, false, false),
        (["stop", "stop"], true, .sleep, true, false, false),
    ]
    for (partials, pause, mode, task, speaking, stops) in table {
        var s = PartialStabilizer()
        var partial = PartialTranscript(text: "", stable: "")
        for (i, text) in partials.enumerated() { partial = pause && i == partials.count - 1 ? s.atPause(text) : s.update(text) }
        let state = StopFastPath.State(mode: mode, taskRunning: task, speaking: speaking)
        #expect(StopFastPath.shouldStop(partial, state: state) == stops, "\(partials) \(mode) task \(task) speaking \(speaking)")
    }
}

@Test func cadenceFollowsDecodeTimeWithinBounds() {
    for (decodeMs, interval) in [(10, 150), (60, 180), (200, 250)] {
        var c = PartialCadence()
        c.record(decodeMs: decodeMs)
        #expect(c.intervalMs == interval && c.isDue(sinceLastMs: interval) && !c.isDue(sinceLastMs: interval - 1), "\(decodeMs)")
    }
}
