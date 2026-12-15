import Testing
import Foundation
@testable import NoHandsCore

@Test func stopWordsMatchExactPhrases() {
    for p in ["stop", "Stop.", "stop it", "Stop that!", "cancel", "Cancel that.", "never mind", "Nevermind", "abort", "halt", "stop the task"] {
        #expect(StopWords.isStop(p), "\(p)")
    }
    for p in ["stop dictating", "", "stop the music", "click stop"] {
        #expect(!StopWords.isStop(p), "\(p)")
    }
}

@Test func stopWordsAcceptRepeatsAndFillers() {
    for p in ["stop stop", "Stop, stop!", "no stop", "stop stop it", "um stop", "uh, cancel that", "stop, never mind"] {
        #expect(StopWords.isStop(p), "\(p)")
    }
    for p in ["um", "no", "the task", "stop the music", "stop dictating", "stop it now and click save", "please"] {
        #expect(!StopWords.isStop(p), "\(p)")
    }
}

@Test func stopWordsTakeUpToThreeWordsAfterStop() {
    for p in ["stop doing that", "stop right now", "stop everything", "Just stop.", "hey stop", "Stopped.", "stopped",
              "no no no", "okay stop it", "alright, stop", "All right, stop.", "stop it right there"] {
        #expect(StopWords.isStop(p), "\(p)")
    }
    // Their own meanings: another object, four or more words, "stop" not first, two "no"s, conversation.
    for p in ["stop dictating", "stop listening", "stop the music", "stop the video", "stop spoken feedback",
              "stop sharing my screen", "stop it now and click save", "click stop", "no no", "stop the screen recording now",
              "stop the timer", "stop youtube", "it stopped working", "that stopped", "stop by later"] {
        #expect(!StopWords.isStop(p), "\(p)")
    }
}

/// NH-214: while a task runs or NoHands speaks, a word that sounds like a stop phrase stops; with nothing running it
/// never does, and phrases with their own meaning never do.
@Test func nearMissStopsOnlyWhileBusy() {
    let table: [(String, Bool)] = [
        ("Aboard.", true), ("Hold.", true), ("Step.", true),
        ("stop the music", false), ("stop dictating", false), ("hold click", false), ("lot", false), ("it stopped working", false),
        ("Nostar.", false), ("home", false), ("go back", false),
    ]
    for (said, busyStop) in table {
        #expect(StopWords.isStop(said, busy: true) == busyStop, "\(said)")
        #expect(!StopWords.isStop(said), "\(said) with nothing running")
        #expect(AttentionGate(configured: "computer").isStop("computer, \(said)", busy: true) == busyStop, "computer, \(said)")
    }
}

@Test func repeatDetectorFindsLoops() {
    let a: [Action] = [.pressKey(KeyChord(.return))], b: [Action] = [.pressKey(KeyChord(.tab))]
    let c: [Action] = [.scroll(.down, amount: 1)]
    typealias L = RepeatDetector.Loop
    // (batches in order, what each record returns)
    let table: [([[Action]], [L?])] = [
        ([a, a, a], [nil, nil, .same]),
        ([a, a, b, a, a], [nil, nil, nil, nil, nil]),
        ([a, a, [], a, a, a], [nil, nil, nil, nil, nil, .same]),
        ([a, b, a, b], [nil, nil, nil, .alternating]),
        ([c, a, b, a, b], [nil, nil, nil, nil, .alternating]),
        ([a, b, a, c], [nil, nil, nil, nil]),
        ([a, b, [], a, b], [nil, nil, nil, nil, nil]),   // an empty batch resets the pattern too
    ]
    for (batches, want) in table {
        var r = RepeatDetector(limit: 3)
        #expect(batches.map { r.record($0) } == want, "\(batches)")
    }
}

@Test func settleIgnoresNumberingAndOrder() {
    let a = ScreenObservation(app: "Safari", windowTitle: "W", url: "u", mode: .command, elements: [
        ObservedElement(number: 1, role: "button", title: "Save"), ObservedElement(number: 2, role: "link", title: "Home")])
    let b = ScreenObservation(app: "Safari", windowTitle: "W", url: "u", mode: .dictation, overlay: "labels", elements: [
        ObservedElement(number: 7, role: "link", title: "Home"), ObservedElement(number: 9, role: "button", title: "Save")])
    #expect(Settle.same(a, b))
}

@Test func settleDetectsDifferences() {
    let e = [ObservedElement(number: 1, role: "button", title: "Save")]
    let a = ScreenObservation(app: "Safari", windowTitle: "W", url: "u", mode: .command, elements: e)
    var b = a; b.windowTitle = "X"; #expect(!Settle.same(a, b))
    b = a; b.url = nil; #expect(!Settle.same(a, b))
    b = a; b.app = "Mail"; #expect(!Settle.same(a, b))
    b = a; b.elements = e + e; #expect(!Settle.same(a, b))
    b = a; b.elements = [ObservedElement(number: 1, role: "link", title: "Save")]; #expect(!Settle.same(a, b))
}

@Test func secondInterruptExits() {
    var p = InterruptPolicy()
    #expect(p.interrupt() == .stopTask)
    #expect(p.interrupt() == .exitNow)
    #expect(p.interrupt() == .exitNow)
    #expect(InterruptPolicy.exitStatus == 130)
}

@Test func settleComparesSurfaceAndValuesButNotNumbers() {
    let a = ScreenObservation(app: "A", mode: .command, elements: [ObservedElement(number: 1, role: "textfield", title: "q", value: "x")])
    var b = a
    #expect(Settle.same(a, b))
    b.elements[0].value = "y"
    #expect(!Settle.same(a, b))
    b = a; b.surface = "menu"
    #expect(!Settle.same(a, b))
    b = a; b.elements[0].number = 7
    #expect(Settle.same(a, b))
}

@Test func settlePolicyIsTheHighestLevelAmongTheActions() {
    let url = URL(string: "https://example.com")!
    let rows: [([Action], SettlePolicy)] = [
        ([], .none),
        ([.wait(ms: 500), .look, .readClipboard], .none),
        ([.typeText("hi"), .wait(ms: 500)], .oneLook),
        ([.typeText("cats\n")], .full),
        ([.typeInto(.label(2), "cats\r")], .full),
        ([.openURL(url, app: nil), .wait(ms: 500)], .full),
        ([.scroll(.down, amount: 3), .waitFor(.mediaPlaying, timeoutMs: 1000)], .oneLook),
        ([.pressKey(KeyChord(.tab))], .oneLook),
        ([.pressKey(KeyChord(.a, [.shift]))], .oneLook),
        ([.pressKey(KeyChord(.return))], .full),
        ([.pressKey(KeyChord(.return, [.shift]))], .full),
        ([.pressKey(KeyChord(.l, [.command]))], .full),
        ([.pressKey(KeyChord(.tab, [.control]))], .full),
        ([.pressKey(KeyChord(.f, [.option]))], .full),
        ([.click(.element(named: "Play"), button: .left, count: 1)], .full),
    ]
    for (actions, expected) in rows { #expect(SettlePolicy.for(actions) == expected, "\(actions)") }
}

@Test func settleWatchStopsOnMatchOrOnAValueThatKeepsTicking() {
    func screen(_ values: String..., title: String = "W", url: String = "u", extra: Bool = false) -> ScreenObservation {
        var els = values.enumerated().map { ObservedElement(number: $0.offset + 1, role: "text", title: "clock", value: $0.element) }
        if extra { els.append(ObservedElement(number: 9, role: "link", title: "New")) }
        return ScreenObservation(app: "Safari", windowTitle: title, url: url, mode: .command, elements: els)
    }
    // Each row is the readings fed in order and the index of the reading that first reports settled (nil: never).
    let rows: [(String, [ScreenObservation], Int?)] = [
        ("two equal", [screen("1"), screen("1")], 1),
        ("ticking value", [screen("1"), screen("2"), screen("3")], 2),
        ("value changes once", [screen("1"), screen("1"), screen("2")], 1),
        ("first change only", [screen("1"), screen("2")], nil),
        ("value with a new element", [screen("1"), screen("2"), screen("3", extra: true)], nil),
        ("title changes while ticking", [screen("1"), screen("2"), screen("3", title: "X")], nil),
        ("url changes while ticking", [screen("1"), screen("2"), screen("3", url: "v")], nil),
    ]
    for (name, readings, settledAt) in rows {
        var watch = SettleWatch()
        let first = readings.firstIndex { watch.feed($0) }
        #expect(first == settledAt, "\(name)")
    }
}
