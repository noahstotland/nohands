import Foundation
import Testing
@testable import NoHandsCore

@Test func theCommandBarHotkeyIsReadFromConfigAndABadValueFallsBackWithOneLine() throws {
    let fallback = Hotkey.defaultKey
    // (config.json, expected setting: nil = off, "fallback", or the hotkey's display)
    let table: [(String, String?)] = [
        ("{}", "⌃⌥⌘Space"),
        (#"{"commandBarHotkey": null}"#, "⌃⌥⌘Space"),
        (#"{"commandBarHotkey": "ctrl + shift + K"}"#, "⌃⇧K"),
        (#"{"commandBarHotkey": "⌘⇧"}"#, "fallback"),
        (#"{"commandBarHotkey": "Command+Option+5"}"#, "⌥⌘5"),
        (#"{"commandBarHotkey": "control+option+f5"}"#, "⌃⌥F5"),
        (#"{"commandBarHotkey": "off"}"#, nil),
        (#"{"commandBarHotkey": ""}"#, nil),
        (#"{"commandBarHotkey": 7}"#, "fallback"),                     // not a string
        (#"{"commandBarHotkey": "option+space"}"#, "fallback"),         // macOS 15 refuses Option-only hotkeys
        (#"{"commandBarHotkey": "option+shift+k"}"#, "fallback"),
        (#"{"commandBarHotkey": "k"}"#, "fallback"),                    // would take a letter from every app
        (#"{"commandBarHotkey": "cmd+space"}"#, "fallback"),            // Spotlight
        (#"{"commandBarHotkey": "ctrl+space"}"#, "fallback"),           // input sources
        (#"{"commandBarHotkey": "ctrl+option+space"}"#, "fallback"),
        (#"{"commandBarHotkey": "cmd+tab"}"#, "fallback"),
        (#"{"commandBarHotkey": "ctrl+return"}"#, "fallback"),          // typing keys
        (#"{"commandBarHotkey": "ctrl+a+b"}"#, "fallback"),             // two keys
        (#"{"commandBarHotkey": "ctrl+fn+a"}"#, "fallback"),
    ]
    for (json, want) in table {
        let setting = try AppConfig.load(from: Data(json.utf8), environment: [:]).commandBarShortcut
        switch (setting, want) {
        case (.off, nil): break
        case (.fallback(let h, let line), "fallback"):
            #expect(h == fallback && !line.contains("\n") && line.hasSuffix("using ⌃⌥⌘Space"), "\(json)")
        case (.on(let h), let want?) where want != "fallback":
            #expect(h.display == want, "\(json)")
        default:
            Issue.record("\(json): got \(setting)")
        }
    }
    // Carbon's numbers for the default: kVK_Space 49, controlKey | optionKey | cmdKey.
    #expect(fallback.carbonKeyCode == 49 && fallback.carbonModifiers == 0x1000 | 0x800 | 0x100)
}

@Test func theCommandBarOpensSubmitsWalksItsHistoryAndEscapeStopsOnlyWhatRuns() {
    var bar = CommandBarState()
    let opened = bar.toggle()
    #expect(opened && bar.isOpen)
    let empty = bar.submit()
    #expect(empty == nil && bar.isOpen)        // an empty field stays open
    for line in ["close tab", "  text emily running late ", "close tab", "close tab"] {
        if !bar.isOpen { bar.open() }
        bar.text = line
        let sent = bar.submit()
        #expect(sent == line.trimmingCharacters(in: .whitespaces))
        let reopened = bar.toggle()                    // the hotkey does nothing while a request is handed over
        let ran = bar.focusReturned(), again = bar.focusReturned()
        #expect(!reopened && ran == sent && again == nil && bar.phase == .closed)
    }
    #expect(bar.history == ["close tab", "text emily running late", "close tab"])   // a repeat of the newest is kept once
    bar.open()
    bar.text = "half typed"
    // (key, the field afterwards)
    let walk: [(Bool, String)] = [(true, "close tab"), (true, "text emily running late"), (true, "close tab"),
                                  (true, "close tab"), (false, "text emily running late"), (false, "close tab"),
                                  (false, "half typed"), (false, "half typed")]
    for (up, want) in walk {
        if up { bar.up() } else { bar.down() }
        #expect(bar.text == want)
    }
    let idle = bar.escape(running: false)
    #expect(idle == .close && bar.phase == .closed && bar.text.isEmpty)
    bar.open()
    let busy = bar.escape(running: true)
    #expect(busy == .stopAndClose && !bar.isOpen)
    bar.open()
    let closed = bar.toggle()
    #expect(!closed && bar.phase == .closed)
    var long = CommandBarState()
    for n in 0..<30 { long.open(); long.text = "request \(n)"; _ = long.submit(); _ = long.focusReturned() }
    #expect(long.history.count == CommandBarState.historyLimit && long.history.last == "request 29")
}

@Test func typedTextEntersAsAddressedExactSpeechThatDictationAndSleepDoNotSwallow() {
    let gate = AttentionGate(configured: "computer")
    // (typed, attention word on, what enters the pipeline)
    let entry: [(String, Bool, String?)] = [
        ("close tab", false, "close tab"),
        ("  close tab\n", false, "close tab"),
        ("close tab", true, "computer, close tab"),
        ("computer, close tab", true, "computer, close tab"),   // typed with the word: unchanged
        ("computer", true, nil),
        ("  ", false, nil),
        ("...", false, nil),
    ]
    for (typed, on, want) in entry {
        #expect(TypedEntry.asHeard(typed, attention: on ? gate : .off) == want, "\(typed)")
    }
    #expect(TypedEntry.asHeard(String(repeating: "a", count: 5000), attention: .off)?.count == TypedEntry.maxLength)

    // A near miss of a stop stops a busy task when heard, never when typed; an exact stop stops either way.
    let stops: [(String, EntrySource, Bool)] = [
        ("stop", .typed, true), ("stop", .speech, true), ("computer, stop", .typed, true),
        ("aboard", .speech, true), ("aboard", .typed, false),
    ]
    for (text, source, want) in stops {
        #expect(source.isStop(text, attention: gate, busy: true) == want, "\(text) \(source)")
    }

    // Typed text routes as the same words spoken in command mode, whatever the mode; it changes the mode only when
    // the request does. (mode before, typed, mode after)
    let modes: [(Mode, String, Mode)] = [
        (.command, "close tab", .command), (.dictation, "close tab", .dictation), (.sleep, "close tab", .sleep),
        (.dictation, "text emily running late", .dictation), (.dictation, "stop dictating", .command),
        (.sleep, "wake up", .command), (.command, "start dictating", .dictation), (.sleep, "start dictating", .dictation),
    ]
    for (before, text, after) in modes {
        var spoken = ModeMachine(mode: .command)
        var typed = ModeMachine(mode: before)
        let heard = spoken.route(text)
        let got = typed.routeTyped(text)
        _ = spoken
        if !(before == .dictation && text == "stop dictating") && !(before == .sleep && text == "wake up") {
            #expect(got == heard, "\(before) \(text)")
        }
        #expect(typed.mode == after, "\(before) \(text)")
        if case .execute(let actions) = got { #expect(!actions.contains { if case .typeText = $0 { true } else { false } }) }
    }

    // The corrections log measures the recognizer: a typed entry is never a misheard phrase nor its correction.
    let t0 = Date(timeIntervalSince1970: 1_000)
    func logEntry(_ phrase: String, _ outcome: CommandLogEntry.Outcome, at: Double, typed: Bool) -> CommandLogEntry {
        var e = CommandLogEntry(date: t0.addingTimeInterval(at), phrase: phrase, resolver: .grammar, steps: [],
                                outcome: outcome, durationMs: 500)
        if typed { e.typed = true }
        return e
    }
    for (first, second, kept) in [(false, false, true), (true, false, false), (false, true, false)] {
        let got = Correction.detect(previous: logEntry("close tap", .failed("no tap"), at: 0, typed: first),
                                    next: logEntry("close tab", .done, at: 3, typed: second))
        #expect((got != nil) == kept, "\(first) \(second)")
    }
}
