import Testing
@testable import NoHandsCore

@Test func selfEchoDropsOnlyTheLineHeardInItsWindow() {
    let t0 = ContinuousClock.now
    func at(_ ms: Int) -> ContinuousClock.Instant { t0 + .milliseconds(ms) }
    let line = "Which one, the 7 pm or the 10 pm?"
    let finished = SpokenLine(text: line, start: at(0), end: at(3000))
    let speaking = SpokenLine(text: line, start: at(0), end: nil)
    let cases: [(name: String, transcript: String, end: Int, spoken: SpokenLine?, echo: Bool)] = [
        ("inside the window", "which one the 7 pm or the 10 pm", 2500, finished, true),
        ("within the tail", "which one the 7 pm or the 10 pm", 3900, finished, true),
        ("after the tail", "which one the 7 pm or the 10 pm", 4100, finished, false),
        ("before the line began", "which one the 7 pm or the 10 pm", -10, finished, false),
        ("still speaking, open window", "which one the 7 pm or the 10 pm", 60_000, speaking, true),
        ("different command", "open safari and go to the news", 2500, finished, false),
        ("mostly overlapping", "which one the 7 pm please", 2500, finished, true),
        ("a few shared words", "go to the 10 pm showing", 2500, finished, false),
        ("short transcript, all words in line", "the 10 pm", 2500, finished, true),
        ("short transcript, one word not in line", "10 pm yes", 2500, finished, false),
        ("one word, in the line", "which", 2500, finished, true),
        ("one word, not in the line", "yes", 2500, finished, false),
        ("nothing spoken", "which one the 7 pm or the 10 pm", 2500, nil, false),
        ("empty transcript", "  ", 2500, finished, false),
    ]
    for c in cases {
        #expect(SelfEcho.isEcho(transcript: c.transcript, utteranceEnd: at(c.end), spoken: c.spoken) == c.echo, "\(c.name)")
    }
}

/// Plan P5: words heard over a waiting question are judged against the line playing when they ended. A few of the
/// question's words may be the answer or its echo, so they are asked again, never taken; the whole line repeated is
/// an echo; a line cut earlier still catches its late echo; and words not in the line are the user.
@Test func wordsHeardOverAQuestionAreTheUserAnEchoOrAskedAgain() {
    let t0 = ContinuousClock.now
    func at(_ ms: Int) -> ContinuousClock.Instant { t0 + .milliseconds(ms) }
    let confirm = "Say yes to send a text message."
    let choice = "Which one: Emily Chen or Emily Park?"
    let asking = SpokenLine(text: confirm, start: at(0))
    let cutThenAgain = [SpokenLine(text: choice, start: at(0), end: at(1500)),
                        SpokenLine(text: QuestionSpeech.againLine, start: at(1500))]
    // (name, transcript, utterance end, lines, question waiting, verdict)
    let cases: [(String, String, Int, [SpokenLine], String?, SelfEcho.Verdict)] = [
        ("its own yes", "yes", 800, [asking], confirm, .again),
        ("a yes with nothing waiting", "yes", 800, [asking], nil, .echo),
        ("the whole line heard back", "say yes to send a text message", 800, [asking], confirm, .echo),
        ("a no is the user", "no", 800, [asking], confirm, .user),
        ("stop words not in the line", "cancel that", 800, [asking], confirm, .user),
        ("one of the names", "emily park", 1200, cutThenAgain, choice, .again),
        ("late echo of the cut question", "emily chen", 1400, cutThenAgain, choice, .again),
        ("the answer over say that again", "emily park", 1900, cutThenAgain, choice, .user),
        ("say that again heard back", "say that again", 1900, cutThenAgain, choice, .echo),
        ("after every window", "emily park", 9000, [SpokenLine(text: choice, start: at(0), end: at(2000))], choice, .user),
    ]
    for (name, transcript, end, lines, question, verdict) in cases {
        #expect(SelfEcho.verdict(transcript: transcript, utteranceEnd: at(end), lines: lines, question: question) == verdict, "\(name)")
    }
}

/// Plan P5: a wait for an answer never ends while NoHands still speaks, and a line that ended after the ask gives the
/// full timeout from its end.
@Test func anAnswerWaitCountsFromTheEndOfTheSpokenLine() {
    let t0 = ContinuousClock.now
    func at(_ s: Int) -> ContinuousClock.Instant { t0 + .seconds(s) }
    // (line, now, more)
    let table: [(SpokenLine?, Int, Duration?)] = [
        (nil, 30, nil),
        (SpokenLine(text: "q", start: at(0)), 30, AnswerDeadline.poll),
        (SpokenLine(text: "q", start: at(0), end: at(20)), 30, .seconds(20)),
        (SpokenLine(text: "q", start: at(0), end: at(20)), 50, nil),
        (SpokenLine(text: "q", start: at(-5), end: at(-1)), 30, nil),   // ended before the ask
    ]
    for (line, now, more) in table {
        #expect(AnswerDeadline.more(now: at(now), asked: at(0), timeout: .seconds(30), spoken: line) == more, "\(String(describing: line)) \(now)")
    }
}
