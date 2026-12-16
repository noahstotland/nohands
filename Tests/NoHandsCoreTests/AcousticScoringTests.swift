import Foundation
import Testing
@testable import NoHandsCore

private let grammar = CommandGrammar()
private let names = ["Pricing", "Sign in", "pricing", "Contact our sales team about pricing", "42"]

@Test func acousticScoringRunsOnlyOnShortCommandModeUtterancesThatAreNotCommandsAsHeard() {
    let macros = try! JSONDecoder().decode(Macros.self, from: Data(#"{"morning": ["open mail"]}"#.utf8))
    // (case, transcript, seconds, mode, screen names, scored)
    let table: [(String, String, Double, Mode, [String], Bool)] = [
        ("a misheard command", "Time.", 0.8, .command, [], true),
        ("a near miss", "Select Hall.", 0.8, .command, [], true),
        ("a command as heard", "Tab.", 0.8, .command, [], false),
        ("dictation", "Time.", 0.8, .dictation, [], false),
        ("asleep", "Time.", 0.8, .sleep, [], false),
        ("long audio", "Time.", 3.5, .command, [], false),
        ("many words", "we ran out of coffee again today", 2, .command, [], false),
        ("a stop phrase", "Stop.", 0.5, .command, [], false),
        ("a macro", "Morning.", 0.5, .command, [], false),
        ("a name not on screen", "Click for the two.", 1, .command, names, true),
        ("a name with nothing on screen", "Click for the two.", 1, .command, [], false),
        ("a name on screen", "Click pricing.", 1, .command, names, false),
        ("a numbered click as heard", "Click 42.", 1, .command, names, false),
        ("a numbered click with a lead word", "Click on 5.", 1, .command, names, false),
    ]
    for (name, text, seconds, mode, screen, scored) in table {
        let context = AcousticContext(mode: mode, screenNames: screen)
        #expect(AcousticCandidates.shouldScore(text, seconds: seconds, context: context, grammar: grammar, macros: macros) == scored, "\(name)")
    }
    // While NoHands speaks, the words may be its own echo: left for the echo check as heard.
    #expect(!AcousticCandidates.shouldScore("Time.", seconds: 0.8, context: AcousticContext(speaking: true), grammar: grammar))
    // A reply to a waiting task ("Go on." resumes it) is not a command to rescore.
    #expect(!AcousticCandidates.shouldScore("Go on.", seconds: 0.8, context: AcousticContext(taskRunning: true, awaitingAnswer: true), grammar: grammar))
    // While a task runs, a word that sounds like a stop is a stop (NH-227): never rescored into something else.
    #expect(!AcousticCandidates.shouldScore("Aboard.", seconds: 0.8, context: AcousticContext(taskRunning: true), grammar: grammar))
    #expect(AcousticCandidates.shouldScore("Aboard.", seconds: 0.8, context: AcousticContext(), grammar: grammar))
}

@Test func candidateSetIsRankedCappedAndKeepsNamesToTheirLead() {
    func build(_ text: String, _ context: AcousticContext, cap: Int = AcousticCandidates.cap) -> [AcousticCandidate] {
        AcousticCandidates.build(for: text, context: context, grammar: grammar, cap: cap)
    }
    let context = AcousticContext(frontmost: "com.apple.mail", screenNames: names, appNames: ["Figma"], vocabulary: ["Ansible"],
                                  taskRunning: true)
    let click = build("Click for the two.", context)
    // (case, holds)
    let table: [(String, Bool)] = [
        ("stop phrases first while a task runs", click.prefix(AcousticCandidates.stopPhrases.count).allSatisfy { $0.source == .stop }),
        ("then the screen names and the user's words in the heard lead, each once, unusable ones left out",
         click.filter { $0.source == .name }.map(\.text) == ["click Pricing", "click Sign in", "click Ansible"]),
        ("names before the front app's pack, the pack before the global phrases",
         click.firstIndex { $0.text == "send" }! > click.lastIndex { $0.source == .name }!
             && click.firstIndex { $0.text == "send" }! < click.firstIndex { $0.text == "go back" }!),
        ("numbered commands in digits", click.contains { $0.text == "click 42" }),
        ("no stop phrase without a task, not even as a command", !build("Time.", AcousticContext()).contains { $0.source == .stop || StopWords.isStop($0.text) }),
        ("no names without a name lead", !build("Time.", context).contains { $0.source == .name }),
        ("open takes app names", build("Open fig ma.", context).filter { $0.source == .name }.map(\.text) == ["open Figma", "open Ansible"]),
        ("capped", build("Click for the two.", context, cap: 12).count == 12),
    ]
    for (name, holds) in table { #expect(holds, "\(name)") }
}

@Test func acousticCandidatesThatNeedTheExactWordsAreMarkedRefused() {
    let mail = AcousticCandidates.build(for: "Time.", context: AcousticContext(frontmost: "com.apple.mail"), grammar: grammar)
    // NH-191's refused classes: close, quit, delete, lock, Return, Space, a held state, asks first, send, and a refused
    // phrase's actions by another name ("undo" is Mail's "undo send"), and a numbered click (an unchecked label or cell).
    let refused = ["close tab", "quit app", "delete word", "lock screen", "enter", "space", "hold click", "start dictating",
                   "empty trash", "send", "undo", "click 42", "double click 7"]
    let allowed = ["go back", "next tab", "tab 3", "scroll down", "escape"]
    for phrase in refused + allowed {
        #expect(mail.first { $0.text == phrase }?.refused == refused.contains(phrase), "\(phrase)")
    }
    // Screen names keep their case and punctuation; a name that is hard to take back is refused all the same.
    let screen = AcousticContext(screenNames: ["Close", "Quit", "Archive", "Don't Save", "Log Out", "Restart", "Close…", "Seven",
                                               "Pricing"])
    let named = AcousticCandidates.build(for: "Click clothes.", context: screen, grammar: grammar).filter { $0.source == .name }
    #expect(named.map(\.text) == screen.screenNames.map { "click \($0)" })
    #expect(named.map(\.refused) == [true, true, true, true, true, true, true, true, false])
}

@Test func acceptRuleReplacesTheTranscriptOnlyWithAnAllowedClearWinner() {
    func candidate(_ text: String, _ source: AcousticSource = .command, refused: Bool = false, outcome: String? = nil) -> AcousticCandidate {
        AcousticCandidate(text: text, source: source, outcome: outcome ?? text, refused: refused)
    }
    let margins = AcousticMargins(transcript: 0, runnerUp: 0.5)
    let heard = AcousticScore(raw: -20, tokens: 2)   // -0.8 a frame over 10 frames with the bonus
    // (case, candidates, task running, reason)
    let table: [(String, [(AcousticCandidate, AcousticScore)], Bool, AcousticReason)] = [
        ("clear winner", [(candidate("next tab"), .init(raw: -10, tokens: 2)), (candidate("tab 3"), .init(raw: -20, tokens: 2))], false, .accepted),
        ("refused winner keeps the transcript", [(candidate("close tab", refused: true), .init(raw: -5, tokens: 2))], false, .refused),
        ("stop without a task", [(candidate("stop", .stop), .init(raw: -5, tokens: 1))], false, .noTask),
        ("stop while a task runs", [(candidate("stop", .stop), .init(raw: -5, tokens: 1))], true, .accepted),
        ("worse than the transcript", [(candidate("next tab"), .init(raw: -25, tokens: 2))], false, .belowTranscript),
        ("runner-up too close", [(candidate("next tab"), .init(raw: -10, tokens: 2)), (candidate("last tab"), .init(raw: -12, tokens: 2))], false, .runnerUpClose),
        ("a close second that does the same", [(candidate("go back", outcome: "back"), .init(raw: -10, tokens: 2)),
                                               (candidate("back", outcome: "back"), .init(raw: -10.5, tokens: 2))], false, .accepted),
        ("fewer tokens are no shortcut", [(candidate("click train"), .init(raw: -18, tokens: 2)),
                                          (candidate("click clack"), .init(raw: -20, tokens: 4))], false, .accepted),
        ("nothing aligns", [(candidate("next tab"), .init(raw: -.infinity, tokens: 2))], false, .noCandidate),
    ]
    for (name, scored, task, reason) in table {
        let verdict = AcousticChoice.decide(transcript: heard, candidates: scored, frames: 10, margins: margins, taskRunning: task)
        #expect(verdict.reason == reason, "\(name)")
    }
    // The token bonus put the longer phrase ahead; an unalignable transcript never lets a candidate through.
    let longer = AcousticChoice.decide(transcript: heard, candidates: table[7].1, frames: 10, margins: margins, taskRunning: false)
    #expect(longer.replacement == "click clack")
    let unaligned = AcousticChoice.decide(transcript: .init(raw: -.infinity, tokens: 9), candidates: table[0].1, frames: 10,
                                          margins: margins, taskRunning: false)
    #expect(unaligned.reason == .belowTranscript)
}

@Test func acousticConfigKeysParseClampAndDefault() throws {
    // (case, JSON, scoring, margin, runner-up margin)
    let table: [(String, String, Bool, Double, Double)] = [
        ("defaults", "{}", false, 0, 0.2),
        ("set", #"{"acousticScoring": true, "acousticMargin": -0.3, "acousticRunnerUpMargin": 0.4}"#, true, -0.3, 0.4),
        ("clamped", #"{"acousticMargin": -9, "acousticRunnerUpMargin": 9}"#, false, -2, 2),
        ("wrong types keep the defaults", #"{"acousticScoring": "yes", "acousticMargin": "big"}"#, false, 0, 0.2),
    ]
    for (name, json, scoring, margin, runnerUp) in table {
        let config = try AppConfig.load(from: Data(json.utf8), environment: [:])
        #expect(config.acousticScoring == scoring && config.acousticMargin == margin && config.acousticRunnerUpMargin == runnerUp, "\(name)")
    }
}

/// The retune (P3): a setting replaces only what the accept rule accepts under it, and the recommendation never buys
/// correct files with more wrong commands or false accepts.
@Test func acousticSweepRecommendsOnlyASettingNoWorseThanScoringOff() {
    // 10 frames. "save" scores 1 a frame above the transcript "Say."; "safe mode" (does something else) is close behind
    // only with a large token bonus.
    let save = AcousticCandidate(text: "save", source: .command, outcome: "save", refused: false)
    let safe = AcousticCandidate(text: "safe mode", source: .command, outcome: "safe", refused: false)
    let said = AcousticSweep.Utterance(heard: "Say.", transcript: AcousticScore(raw: -30, tokens: 1),
                                       candidates: [(save, AcousticScore(raw: -20, tokens: 1)), (safe, AcousticScore(raw: -48, tokens: 5))],
                                       frames: 10, taskRunning: true)
    let file = AcousticSweep.File(expect: .command, short: true, heard: ["Say."], scored: [said])
    let strict = AcousticSetting(transcript: 2, runnerUp: 0.2, tokenBonus: 6)
    let loose = AcousticSetting(transcript: 0, runnerUp: 0.2, tokenBonus: 6)
    let bonusHeavy = AcousticSetting(transcript: 0, runnerUp: 0.2, tokenBonus: 8)   // "safe mode" now wins
    #expect(AcousticSweep.heard(file, setting: nil) == ["Say."])
    #expect(AcousticSweep.heard(file, setting: strict) == ["Say."])
    #expect(AcousticSweep.heard(file, setting: loose) == ["save"])
    #expect(AcousticSweep.heard(file, setting: bonusHeavy) == ["safe mode"])

    // A second file whose own words are already right: "loose" makes it wrong.
    let fine = AcousticSweep.File(expect: .command, short: false, heard: ["close tab"], scored: [
        AcousticSweep.Utterance(heard: "close tab", transcript: AcousticScore(raw: -30, tokens: 2),
                                candidates: [(save, AcousticScore(raw: -10, tokens: 1))], frames: 10, taskRunning: true),
    ])
    func verdict(_ i: Int, _ heard: [String]) -> SpeechVerdict {
        let want = i == 0 ? "save" : "close tab"
        return heard == [want] ? .correct : heard.first?.hasSuffix(".") == true ? .model : .wrong
    }
    let rows = AcousticSweep.rows([file], settings: [strict, loose, bonusHeavy], verdict: verdict)
    #expect(rows.map(\.correct) == [0, 0, 1, 0])
    #expect(AcousticSweep.recommend(rows, current: strict)?.setting == loose)
    let both = AcousticSweep.rows([file, fine], settings: [strict, loose], verdict: verdict)
    #expect(both.map(\.wrong) == [0, 0, 1])
    #expect(AcousticSweep.recommend(both, current: strict) == nil)   // one more right, one more wrong: keep it off
}
