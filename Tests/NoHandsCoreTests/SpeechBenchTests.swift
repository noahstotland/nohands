import Foundation
import Testing
@testable import NoHandsCore

@Test func wordErrorsCountEditsAfterNormalising() {
    let table: [(ref: String, hyp: String, errors: Int, words: Int)] = [
        ("scroll down ten", "Scroll down 10.", 0, 3),
        ("click forty two", "click 42", 0, 3),
        ("volume forty percent", "Volume 40%.", 0, 3),
        ("that's right", "That’s right!", 0, 2),
        ("new tab", "new tap", 1, 2),               // substitution
        ("go back", "go back now", 1, 2),           // insertion
        ("scroll down ten", "scroll ten", 1, 3),    // deletion
        ("close tab", "", 2, 2),                    // nothing heard
        ("", "hello", 1, 0),
        ("x-ray", "x ray", 0, 2),
        ("minus ten", "-10", 0, 2),
        ("f sixteen", "F-16", 0, 2),
    ]
    for row in table {
        let got = SpeechScore.wordErrors(reference: row.ref, hypothesis: row.hyp)
        #expect(got.errors == row.errors && got.words == row.words, "\(row.ref) / \(row.hyp)")
    }
}

@Test func heardTranscriptsRouteAsThePipelineDoes() {
    let g = CommandGrammar()
    let slack = "com.tinyspeck.slackmacgap"
    let table: [(heard: [String], mode: Mode, after: [String], app: String?, focused: Bool, want: [SpeechOutcome])] = [
        (["Scroll down 10."], .command, [], nil, false, [.actions([.scroll(.down, amount: 10)])]),
        (["Stop."], .command, [], nil, false, [.stop]),
        (["never mind"], .dictation, [], nil, false, [.stop]),     // a stop is checked first, as while a task runs
        (["book me a flight to boston"], .command, [], nil, false, [.model]),
        (["hello there"], .dictation, [], nil, false, [.actions([.typeText("Hello there")])]),
        (["empty the trash"], .command, [], nil, false, [.asksFirst(g.parse("empty the trash") ?? [])]),
        (["jump to general"], .command, [], slack, false, [.actions(g.parse("jump to general", frontmost: slack) ?? [])]),
        (["replace coffee with tea"], .command, [], nil, true, [.actions(g.parse("replace coffee with tea", textFocused: true) ?? [])]),
        (["replace coffee with tea"], .command, [], nil, false, [.model]),
        (["scratch that"], .dictation, ["hello"], nil, false, [.actions(Array(repeating: .pressKey(KeyChord(.delete)), count: 5))]),
        (["scratch that"], .dictation, [], nil, false, [.nothing]),
        (["click"], .command, [], nil, false, [.actions([.click(.cursor, button: .left, count: 1)])]),
        (["click", "forty two"], .command, [], nil, false, [.actions([.click(.cursor, button: .left, count: 1)]), .model]),
        (["start dictating", "hello"], .command, [], nil, false, [.actions([.setMode(.dictation)]), .actions([.typeText("Hello")])]),
        (["anything at all"], .sleep, [], nil, false, [.nothing]),
        (["forget that route"], .command, [], nil, false, [.forgetRoutes(all: false)]),
    ]
    for row in table {
        let got = SpeechBench.outcomes(row.heard, mode: row.mode, after: row.after, frontmost: row.app,
                                       focused: row.focused, grammar: g)
        #expect(got == row.want, "\(row.heard)")
    }
}

@Test func verdictJudgesEachExpectation() {
    let back: SpeechOutcome = .actions([.pressKey(KeyChord(.leftBracket, [.command]))])
    let tab: SpeechOutcome = .actions([.pressKey(KeyChord(.t, [.command]))])
    let typed: SpeechOutcome = .actions([.typeText("Hi")])
    let table: [(SpeechExpect, [SpeechOutcome], [SpeechOutcome], SpeechVerdict)] = [
        (.command, [back], [back], .correct),
        (.command, [back], [.nothing, back], .correct),      // an ignored piece does not count
        (.command, [back], [tab], .wrong),
        (.command, [back], [back, tab], .wrong),             // split into two commands
        (.command, [back], [.model], .model),
        (.command, [.actions([.volume(.by(10))])], [.actions([.volume(.by(-10))])], .wrong),   // the sign counts
        (.command, [back], [], .missed),
        (.command, [back], [.nothing], .missed),
        (.command, [.model], [.model], .invalid),            // the entry's own text is not a command
        (.stop, [.stop], [.stop], .correct),
        (.stop, [.stop], [.model], .model),
        (.stop, [back], [back], .invalid),
        (.model, [.model], [.model], .correct),
        (.model, [.model], [tab], .wrong),
        (.model, [.model], [], .missed),
        (.dictation, [typed], [typed], .correct),
        (.dictation, [typed], [.actions([.typeText("High")])], .wrong),
        (.dictation, [typed], [.actions([.typeText("hi.")])], .correct),          // case and punctuation don't count
        (.command, [.actions([.typeText("see you at five")])], [.actions([.typeText("See you at 5.")])], .correct),
        (.command, [.actions([.typeText("see you at five")])], [.actions([.typeText("C U at 5.")])], .wrong),
        (.nothing, [.model], [.model], .correct),            // sent to the model is not a false accept
        (.nothing, [.model], [], .correct),
        (.nothing, [.model], [tab], .falseAccept),
        (.nothing, [.model], [.stop], .falseAccept),
        (.nothing, [.model], [.asksFirst([.pressKey(KeyChord(.return))])], .falseAccept),
        (.nothing, [tab], [tab], .falseAccept),               // its own words are a command
        (.nothing, [tab], [.model], .correct),
    ]
    for (expect, reference, heard, want) in table {
        #expect(SpeechBench.verdict(expect: expect, reference: reference, heard: heard) == want, "\(expect) \(heard)")
    }
}

@Test func tallyCountsRatesAndPercentilesPerGroup() {
    func r(_ expect: SpeechExpect, _ verdict: SpeechVerdict, voice: String = "A", toModel: Bool = false,
           errors: Int = 0, words: Int = 2, total: Double? = 100) -> SpeechResult {
        SpeechResult(file: "f", text: "t", expect: expect, family: "x", voice: voice, rate: nil, snr: nil, heard: "",
                     outcome: "", verdict: verdict, toModel: toModel, wordErrors: errors, words: words,
                     endpointMs: total, asrMs: 0, holdMs: 0, totalMs: total, asrTotalMs: 50, audioSeconds: 1)
    }
    let results = [
        r(.command, .correct, total: 100), r(.command, .model, voice: "B", toModel: true, errors: 1, total: 300),
        r(.command, .missed, voice: "B", errors: 2, total: nil), r(.command, .invalid, total: 900),
        r(.nothing, .falseAccept, total: 200), r(.nothing, .correct, voice: "B", toModel: true, total: 400),
    ]
    let t = SpeechTally(results)
    #expect(t.files == 6 && t.scored == 5 && t.invalid == 1 && t.correct == 2)
    #expect(t.accuracy == 0.4)
    #expect(t.commands == 3 && t.commandsToModel == 1 && t.modelShare == 1.0 / 3)
    #expect(t.distractors == 2 && t.falseAccepts == 1 && t.falseAcceptRate == 0.5 && t.distractorsToModel == 1)
    #expect(t.wordErrorRate == 0.25)                            // 3 errors over 12 words, invalid files included
    #expect(t.totalP50Ms == 300 && t.totalP95Ms == 900)         // nearest rank over files that released something
    let byVoice = SpeechTally.grouped(results, by: \.voice)
    #expect(byVoice.map(\.key) == ["A", "B"])
    #expect(byVoice.map(\.tally.files) == [3, 3] && byVoice.map(\.tally.correct) == [1, 1])
    #expect(SpeechTally([]).accuracy == nil && SpeechTally([]).totalP50Ms == nil)
    // NH-228: cut-offs and slow commands (correct, endpoint 1000 ms or more), and the end-of-turn rows.
    var slow = r(.command, .correct, total: 1200), cut = r(.command, .missed, total: 1500), early = r(.model, .correct, total: 1400)
    cut.cutOff = true
    slow.endOfTurnMs = 150
    early.endOfTurnMs = -40
    let more = SpeechTally(results + [slow, cut])
    #expect(more.cutOffs == 1 && more.slowCommands == 1)
    let rows = EndOfTurnRow.grouped([slow, cut, early], by: { $0.expect.rawValue }, floorMs: 200)
    #expect(rows == [EndOfTurnRow(key: "command", files: 2, marked: 1, early: 0, savedP50Ms: 1000, savedP95Ms: 1000),
                     EndOfTurnRow(key: "model", files: 1, marked: 1, early: 1, savedP50Ms: nil, savedP95Ms: nil)])
    let report = SpeechBenchReport(settings: .init(asrModel: "v2", silenceMs: 1, earlySilenceMs: 1, mergeWindowMs: 1,
                                                   mergeWindowUnfinishedMs: 1, realTime: false, userConfig: false),
                                   results: results)
    #expect(abs((report.realTimeFactor ?? 0) - 0.05) < 1e-9)
    #expect(report.breakdowns["voice"]?["B"]?.files == 3 && report.breakdowns["expect"]?["nothing"]?.falseAccepts == 1)
    // NH-267: a recorded voice is reported apart, with its one- and two-word commands and stops by phrase.
    func own(_ text: String, _ expect: SpeechExpect, _ verdict: SpeechVerdict) -> SpeechResult {
        var x = r(expect, verdict, voice: "own", total: 100)
        x.text = text
        return x
    }
    let real = [own("tab", .command, .correct), own("tab", .command, .wrong), own("halt", .stop, .missed),
                own("scroll down a bit", .command, .correct), own("tab", .nothing, .correct)]
    let split = SpeechBenchReport(settings: report.settings, results: results + real).bySource
    #expect(split.keys.sorted() == ["real voice", "synthetic"] && split["synthetic"]?.overall.files == 6)
    #expect(split["real voice"]?.overall.files == 5 && split["real voice"]?.byExpect["command"]?.files == 3)
    #expect(split["real voice"]?.shortCommands.files == 3 && split["real voice"]?.shortCommands.correct == 1)
    #expect(split["real voice"]?.shortByPhrase.mapValues(\.accuracy) == ["tab": 0.5, "halt": 0])
}

@Test func corpusPlanSpreadsPhrasesOverEveryCondition() {
    let phrases = (0..<42).map { SpeechPhrase(text: "p\($0)", expect: .command, family: "f") }
    let voices = ["Samantha", "Daniel", "Karen", "Moira", "Tessa", "Rishi", "Fred"]
    let plan = SpeechCorpusPlan.renderings(phrases: phrases, voices: voices, rates: [140, 180, 230],
                                           noise: [nil, 20, 10, 5], copies: 2)
    #expect(plan.count == 84)
    #expect(Set(plan.map(\.file)).count == 84)
    #expect(Set(plan.map { "\($0.voice)|\($0.rate)|\($0.snr ?? -1)" }).count == 84)   // every combination once
    #expect(plan[0].file == "0000-samantha-140-clean.wav" && plan[1].file == "0001-daniel-180-snr20.wav")
    #expect(plan[0].phrase == plan[1].phrase && plan[0].voice != plan[1].voice)
    #expect(plan == SpeechCorpusPlan.renderings(phrases: phrases, voices: voices, rates: [140, 180, 230],
                                                noise: [nil, 20, 10, 5], copies: 2))
    #expect(SpeechCorpusPlan.renderings(phrases: phrases, voices: [], rates: [140], noise: [nil], copies: 2).isEmpty)

    let stop = SpeechPhrase(text: "stop", expect: .stop, family: "stop")
    let typed = SpeechPhrase(text: "hello", expect: .dictation, family: "d", mode: .dictation)
    let done = SpeechCorpusEntry(phrase: stop, file: "0000-own.wav", voice: "own", rate: nil, snr: nil, speechEnd: nil)
    let list = [stop, typed, stop, SpeechPhrase(text: "hello", expect: .nothing, family: "x")]
    #expect(SpeechCorpusPlan.pendingRecordings(phrases: list, recorded: [done]).map(\.expect) == [.dictation, .nothing])
    #expect(SpeechCorpusPlan.pendingRecordings(phrases: list, recorded: [], only: .expect(.stop)) == [stop])
    // NH-267: the short commands first, a named phrase again (recorded or not), and a new take replaces the old one.
    let long = SpeechPhrase(text: "scroll down a little", expect: .command, family: "scroll")
    let tab = SpeechPhrase(text: "new tab", expect: .command, family: "tabs")
    #expect(SpeechCorpusPlan.pendingRecordings(phrases: list + [long, tab], recorded: [done], only: .short) == [tab])
    #expect(SpeechCorpusPlan.pendingRecordings(phrases: list + [long], recorded: [done], redo: ["Stop!"]) == [stop])
    let retake = SpeechCorpusEntry(phrase: stop, file: "0000-own.wav", voice: "own", rate: nil, snr: 1, speechEnd: nil)
    let other = SpeechCorpusEntry(phrase: typed, file: "0001-own.wav", voice: "own", rate: nil, snr: nil, speechEnd: nil)
    #expect(SpeechCorpusPlan.replacing([done, other], with: retake) == [other, retake])
}

@Test func noiseMixerHitsTheRatioDeterministically() {
    let speech = [Float](repeating: 0, count: 3200) + (0..<16_000).map { Float(sin(Double($0) / 8)) * 0.1 }
    for snr in [20.0, 10, 5] {
        let mixed = NoiseMixer.mix(speech, snrDB: snr, seed: 7)
        let noise = zip(mixed, speech).map { $0 - $1 }
        let measured = 10 * log10(Double(NoiseMixer.activePower(speech)) / Double(NoiseMixer.power(noise)))
        #expect(abs(measured - snr) < 0.01, "\(snr)")
        #expect(mixed == NoiseMixer.mix(speech, snrDB: snr, seed: 7))
        #expect(mixed != NoiseMixer.mix(speech, snrDB: snr, seed: 8))
    }
    #expect(NoiseMixer.speechEnd(speech + [Float](repeating: 0, count: 1600)) == 19_200)
}

@Test func wavEncodingWritesA16BitMonoFile() {
    let data = WAVFile.encode([0, 0.5, -1, 2], sampleRate: 16_000)
    func u32(_ at: Int) -> UInt32 { data[at..<at + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) } }
    func i16(_ at: Int) -> Int16 { Int16(bitPattern: UInt16(data[at]) | UInt16(data[at + 1]) << 8) }
    #expect(data.count == 44 + 8)
    #expect(String(decoding: data[0..<4], as: UTF8.self) == "RIFF" && String(decoding: data[8..<12], as: UTF8.self) == "WAVE")
    #expect(u32(4) == 44 && u32(24) == 16_000 && u32(40) == 8)
    #expect([i16(44), i16(46), i16(48), i16(50)] == [0, 16384, -32767, 32767])   // clipped
}
