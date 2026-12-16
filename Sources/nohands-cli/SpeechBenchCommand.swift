import Foundation
import NoHandsCore
import NoHandsMac
import os

// `speech-bench <dir> [--real-time] [--json <file>] [--user-config] [--partials on|off] [--end-of-turn on|off|measure]
// [--scoring on|off|shadow] [--margins <transcript>,<runner-up>] [--scores <file>] [--verbose]`: replays every file
// of a corpus folder through the app's speech path (VAD, partial transcripts and the short pause, early close,
// recognizer, vocabulary, merge window, stop check, mode machine, grammar), scores it against the manifest and prints
// the tables. `--partials` overrides `partialTranscripts` (off is the path from before partial transcripts).
// `--end-of-turn` overrides `endOfTurnModel` (NH-228): the end-of-utterance model is loaded, used as the app uses it, and
// also fed each file alone, for the table of when it marks the end beside the silence rule; `measure` only feeds it each
// file alone, so the table's time saved is against the silence rule. Each pack phrase is replayed
// with its manifest `app` as the front app. Executes
// nothing and calls no model. `--enroll <voice>` adds the speaker check (NH-220, see `SpeakerBench`): files in that
// voice are the enrolled set, the others the second-speaker set, and `"self": true` phrases of `--phrases` (default
// scripts/speech-corpus.json) are replayed in `--system-voice` (default Samantha) as NoHands' own speech.
// `--scoring` overrides `acousticScoring` (NH-219; `shadow` scores every eligible file but never replaces its transcript)
// and `--margins` its margins; each file is scored with its manifest `screenNames` as the screen and app names and a
// task running (so stop phrases compete), and `--scores` writes each scored file's best candidates as JSON lines for
// calibration. `--sweep` (P3) scores in shadow, then decides every eligible file again under each setting of a grid of
// `acousticMargin`, `acousticRunnerUpMargin` and the token bonus, and prints accuracy per setting with the current one
// marked and a recommended one (`AcousticSweep`). `--speculate` (plan P1, needs Ollama) adds, for each file whose words
// go to the model, end of speech to first action with speculative start off and on (`SpeculationBench`); `--model`
// picks the local model.

func speechBench(_ args: [String]) async -> Int32 {
    guard let dir = args.first else { usage() }
    var realTime = false, userConfig = false, verbose = false
    var partials: Bool?
    var endOfTurnFlag: Bool?
    var measureOnly = false
    var enrollVoice: String?, systemVoice = "Samantha", phraseFile = defaultPhraseFile
    var scoring: String?, margins: AcousticMargins?, scoresPath: String?, sweep = false
    var speculate = false, localModel: String?
    var jsonPath = (dir as NSString).appendingPathComponent("speech-bench.json")
    var rest = Array(args.dropFirst())
    while let flag = rest.first {
        rest.removeFirst()
        switch flag {
        case "--real-time": realTime = true
        case "--user-config": userConfig = true
        case "--verbose": verbose = true
        case "--json": guard !rest.isEmpty else { usage() }; jsonPath = rest.removeFirst()
        case "--partials":
            guard let value = rest.first, value == "on" || value == "off" else { usage() }
            rest.removeFirst()
            partials = value == "on"
        case "--end-of-turn":
            guard let value = rest.first, ["on", "off", "measure"].contains(value) else { usage() }
            rest.removeFirst()
            endOfTurnFlag = value != "off"
            measureOnly = value == "measure"
        case "--enroll": guard !rest.isEmpty else { usage() }; enrollVoice = rest.removeFirst()
        case "--system-voice": guard !rest.isEmpty else { usage() }; systemVoice = rest.removeFirst()
        case "--phrases": guard !rest.isEmpty else { usage() }; phraseFile = rest.removeFirst()
        case "--scoring":
            guard let value = rest.first, ["on", "off", "shadow"].contains(value) else { usage() }
            rest.removeFirst()
            scoring = value
        case "--margins":
            let parts = (rest.first ?? "").split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2 else { usage() }
            rest.removeFirst()
            margins = AcousticMargins(transcript: parts[0], runnerUp: parts[1])
        case "--scores": guard !rest.isEmpty else { usage() }; scoresPath = rest.removeFirst()
        case "--sweep": sweep = true
        case "--speculate": speculate = true
        case "--model": guard !rest.isEmpty else { usage() }; localModel = rest.removeFirst()
        default: usage()
        }
    }
    let entries: [SpeechCorpusEntry]
    do { entries = try loadManifest(dir) } catch {
        fail("speech-bench: no readable manifest.json in \(dir) (\(error.localizedDescription)); run scripts/make-speech-corpus.sh \(dir)")
    }
    guard !entries.isEmpty else { fail("speech-bench: \(dir)/manifest.json lists no files") }

    var config: AppConfig
    do { config = userConfig ? try loadConfig() : try AppConfig.load(from: nil, environment: [:]) } catch {
        fail("speech-bench: can't read the config: \(error)")
    }
    config.attentionWord = ""   // the corpus does not start with the attention word
    if let partials { config.partialTranscripts = partials }
    if let endOfTurnFlag { config.endOfTurnModel = endOfTurnFlag }
    if sweep && scoring != nil { fail("speech-bench: --sweep sets the scoring itself; leave out --scoring") }
    let scoringMode = sweep ? "shadow" : scoring ?? (config.acousticScoring ? "on" : "off")
    let current = AcousticSetting(transcript: margins?.transcript ?? config.acousticMargin,
                                  runnerUp: margins?.runnerUp ?? config.acousticRunnerUpMargin, tokenBonus: AcousticChoice.tokenBonus)
    var acousticMargins = margins ?? config.acousticMargins
    if scoringMode == "shadow" { acousticMargins.transcript = .infinity }   // scored, never accepted
    if let localModel { config.localModel = localModel }
    let grammar = CommandGrammar(config: config.grammarConfig)
    var speculation: SpeculationBench?
    if speculate {
        let bench = SpeculationBench(config: config, grammar: grammar)
        guard await bench.warmUp() else { fail("speech-bench: --speculate needs Ollama on \(config.ollamaBaseURL) with \(bench.router.model)") }
        speculation = bench
    }
    for warning in phraseMismatches(entries.map(\.phrase), grammar: grammar, macros: config.macros) {
        print("invalid: \(sanitized(warning))")
    }

    let asr: ParakeetTranscriber
    let t0 = ContinuousClock.now
    do {
        asr = try await ParakeetTranscriber(version: config.asrModelVersion)
        for _ in 0..<2 { _ = try await asr.transcribe([Float](repeating: 0, count: 16_000)) }   // the first two runs are cold
    } catch { fail("speech-bench: can't load the speech model: \(error)") }
    var endOfTurn: EndOfTurnModel?
    if config.endOfTurnModel && config.partialTranscripts {
        do { endOfTurn = try await EndOfTurnModel.load() } catch {
            fail("speech-bench: can't load the end-of-utterance model: \(error.localizedDescription)")
        }
    }
    // One bounded detector for the run, as the app has one per model: every call goes through it.
    let bounded = endOfTurn.map { BoundedDetector($0) }
    let timed = bounded.map(TimedDetector.init)
    let scoringContext = OSAllocatedUnfairLock(initialState: AcousticContext())
    let records = OSAllocatedUnfairLock<[AcousticRecord]>(initialState: [])
    var rescore: VoicePipeline.Rescore?
    if scoringMode != "off" {
        let rescorer = AcousticRescorer(margins: acousticMargins, grammar: { grammar }, macros: config.macros,
                                        keepScores: scoresPath != nil || sweep, context: { _ in scoringContext.withLock { $0 } })
        guard await rescorer.load() else { fail("speech-bench: can't load the acoustic scoring model") }
        rescore = { text, audio, end in
            let (out, record) = await rescorer.rescore(text, audio: audio, end: end)
            if let record { records.withLock { $0.append(record) } }
            return out
        }
    }
    var dump: [String] = []
    var sweepFiles: [AcousticSweep.File] = []
    print("files=\(entries.count) asr=\(config.asrModelVersion) silenceMs=\(config.silenceMs) earlySilenceMs=\(config.earlySilenceMs) "
          + "mergeWindowMs=\(config.mergeWindowMs) scoring=\(scoringMode) margins=\(acousticMargins.transcript),\(acousticMargins.runnerUp) partials=\(config.partialTranscripts ? "on" : "off") shortPauseMs=\(config.shortPauseMs) endOfTurn=\(endOfTurn == nil ? "off" : measureOnly ? "measure" : "on") mode=\(realTime ? "real-time" : "fast") config=\(userConfig ? "user" : "defaults") "
          + "load=\(ms(t0.duration(to: .now)))ms")

    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("nohands-speakers-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: scratch) }
    var speakers: SpeakerBench?
    if let enrollVoice {
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            speakers = try await SpeakerBench.prepare(enrolled: enrollVoice, system: systemVoice, config: config,
                                                      grammar: grammar, scratch: scratch)
        } catch { fail("speech-bench: can't enroll \(enrollVoice): \(error.localizedDescription)") }
    }

    let started = ContinuousClock.now
    var results: [SpeechResult] = []
    var fastStops: [Double] = []   // stop files whose partial would have stopped a running task
    for (n, entry) in entries.enumerated() {
        let path = (dir as NSString).appendingPathComponent(entry.file)
        let mode = entry.mode ?? .command
        func outcomes(_ texts: [String]) -> [SpeechOutcome] {
            SpeechBench.outcomes(texts, mode: mode, after: entry.after ?? [], frontmost: entry.app,
                                 focused: entry.focused ?? false, grammar: grammar, macros: config.macros)
        }
        var heard: [String] = []
        var replayFailed = false
        var report: EndpointReplay.Report?
        var clip: [Float] = []
        do {
            // A manifest names files by plain name in its own folder: no paths, no hidden or parent entries.
            guard !entry.file.contains("/"), !entry.file.hasPrefix(".") else { throw NotInFolder() }
            let samples = try loadSamples16k(path: path)
            clip = samples
            let names = entry.screenNames ?? []
            scoringContext.withLock { $0 = AcousticContext(mode: mode, frontmost: entry.app, screenNames: names, appNames: names, taskRunning: true) }
            records.withLock { $0 = [] }
            report = try await EndpointReplay.run(samples: samples, config: config, transcriber: asr, mode: mode,
                                                  realTime: realTime, trueEnd: entry.speechEnd,
                                                  known: entry.known.map(KnownTargets.init) ?? .none, frontmost: entry.app,
                                                  endOfTurn: measureOnly ? nil : timed, rescore: rescore)
            heard = report?.emitted ?? []
            if entry.expect == .stop, let ms = report?.fastStopMs { fastStops.append(ms) }
        } catch {
            print("\(sanitized(entry.file)): can't replay (\(sanitized(error.localizedDescription))); not scored")
            replayFailed = true
        }
        let scored = records.withLock { $0 }
        if scoresPath != nil {
            let reference = outcomes([entry.text])
            dump += scored.map { calibrationLine(entry, $0) { SpeechBench.verdict(expect: entry.expect, reference: reference, heard: outcomes([$0])) } }
        }
        let got = outcomes(heard)
        if sweep {
            let utterances = scored.map { r in
                AcousticSweep.Utterance(heard: r.heard, transcript: r.transcriptScore, candidates: r.scored ?? [],
                                        frames: r.frames, taskRunning: true)
            }
            sweepFiles.append(AcousticSweep.File(expect: entry.expect, short: SpeechCorpusPlan.isShortCommand(text: entry.text, expect: entry.expect),
                                                 heard: replayFailed ? [] : heard, scored: replayFailed ? [] : utterances))
        }
        if !replayFailed { await speakers?.score(entry, samples: clip, heard: heard, outcomes: got) }
        let verdict = replayFailed
            ? .invalid : SpeechBench.verdict(expect: entry.expect, reference: outcomes([entry.text]), heard: got)
        let heardText = heard.joined(separator: " ")
        let wer = SpeechScore.wordErrors(reference: entry.text, hypothesis: heardText)
        var total: Double?
        if !heard.isEmpty, let lag = report?.speechEndLagMs, let asrMs = report?.asrMs {
            total = lag + asrMs + (report?.holdMs ?? 0)
        }
        var result = SpeechResult(
            file: entry.file, text: entry.text, expect: entry.expect, family: entry.family, voice: entry.voice,
            rate: entry.rate, snr: entry.snr, heard: heardText,
            outcome: got.filter { $0 != .nothing }.map(\.description).joined(separator: ", "),
            verdict: verdict, toModel: got.contains(.model),
            wordErrors: replayFailed ? 0 : wer.errors, words: replayFailed ? 0 : wer.words,   // not heard, not scored
            endpointMs: report?.speechEndLagMs, asrMs: report?.asrMs, holdMs: report?.holdMs, totalMs: total,
            asrTotalMs: report?.asrTotalMs ?? 0, audioSeconds: report?.audioSeconds ?? 0,
            acoustic: scored.last?.verdict.reason, acousticMs: scored.isEmpty ? nil : scored.map(\.ms).reduce(0, +))
        result.cutOff = report?.cutOff ?? false
        if let r = report, let total, got.contains(.model), let words = heard.last {
            await speculation?.measure(entry, report: r, released: words, releaseMs: total)
        }
        if let bounded, let trueEnd = report?.trueEnd {
            result.endOfTurnMs = await endOfTurnMark(clip, model: bounded, trueEnd: trueEnd, silenceMs: config.silenceMs)
        }
        results.append(result)
        if verbose || verdict != .correct {
            print("\(verdict.rawValue.uppercased()) \(sanitized(entry.file)) said \"\(sanitized(entry.text))\" heard \"\(sanitized(heardText))\""
                  + " -> \(result.outcome.isEmpty ? "nothing" : result.outcome)")
        }
        if (n + 1) % 50 == 0 { print("... \(n + 1)/\(entries.count)") }
    }

    let report = SpeechBenchReport(
        settings: .init(asrModel: config.asrModelVersion, silenceMs: config.silenceMs, earlySilenceMs: config.earlySilenceMs,
                        mergeWindowMs: config.mergeWindowMs, mergeWindowUnfinishedMs: config.mergeWindowUnfinishedMs,
                        realTime: realTime, userConfig: userConfig),
        results: results)
    print("")
    for grouping in SpeechBenchReport.groupings {
        printTable(grouping.name, rows: SpeechTally.grouped(results, by: grouping.key))
    }
    printTable("overall", rows: [("all", report.overall)])
    // A real voice apart from the synthetic ones (NH-267), with the short commands P3 retunes called out.
    for (source, summary) in report.bySource.sorted(by: { $0.key < $1.key })
    where source == "real voice" || report.bySource.count > 1 {
        printTable("expect, \(source)", rows: summary.byExpect.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
                   + [("all", summary.overall), ("short (1-2 words)", summary.shortCommands)])
        if source == "real voice" {
            printTable("short command, real voice", rows: summary.shortByPhrase.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
        }
    }
    let o = report.overall
    let correctCommands = results.filter { $0.expect == .command && $0.verdict == .correct }.count
    print("cut-offs \(o.cutOffs)/\(o.scored)  slow commands (correct, endpoint >= 1000ms) \(o.slowCommands)/\(correctCommands)")
    if endOfTurn != nil {
        print("")
        print("end-of-utterance model beside the silence rule (marked: files it marked the end in; early: before the true end;")
        print("saved: this run's close minus its mark, floored at the short pause, on files it marked after the end;")
        print("with --end-of-turn measure this run's close is the silence rule's)")
        for row in EndOfTurnRow.grouped(results, by: { $0.expect.rawValue }, floorMs: Double(config.shortPauseMs)) {
            print("   \(sanitized(row.key).padding(toLength: 11, withPad: " ", startingAt: 0)) files=\(row.files) marked=\(row.marked) "
                  + "early=\(row.early) saved p50=\(LatencyStats.format(row.savedP50Ms)) p95=\(LatencyStats.format(row.savedP95Ms))")
        }
        if let timed, !measureOnly {
            func times(_ v: [Double]) -> String {
                "p50=\(LatencyStats.format(LatencyStats.percentile(v, 50))) p95=\(LatencyStats.format(LatencyStats.percentile(v, 95))) "
                    + "max=\(LatencyStats.format(v.max())) (\(v.count) calls)"
            }
            print("model time on the audio loop: per piece \(times(await timed.pieceMs))  utterance start \(times(await timed.startMs))")
        }
    }
    func p(_ v: Double?) -> String { LatencyStats.format(v) }
    print("end of speech to action = endpoint (audio time) + recognizer (compute) + merge hold")
    print("endpoint   p50=\(p(report.endpointP50Ms)) p95=\(p(report.endpointP95Ms))")
    print("recognizer p50=\(p(report.asrP50Ms)) p95=\(p(report.asrP95Ms))  real-time factor \(report.realTimeFactor.map { String(format: "%.3f", $0) } ?? "n/a")")
    print("merge hold p50=\(p(report.holdP50Ms)) p95=\(p(report.holdP95Ms))")
    let stopFiles = entries.filter { $0.expect == .stop }.count
    print("fast stop (task running) p50=\(p(LatencyStats.percentile(fastStops, 50))) p95=\(p(LatencyStats.percentile(fastStops, 95))) "
          + "on \(fastStops.count)/\(stopFiles) stop files")
    if scoringMode != "off" {
        let times = results.compactMap(\.acousticMs)
        let replaced = results.filter { $0.acoustic == .accepted }.count
        print("acoustic scoring: scored \(times.count)/\(results.count) files, replaced \(replaced); time per scored file "
              + "p50=\(p(LatencyStats.percentile(times, 50))) p95=\(p(LatencyStats.percentile(times, 95))), "
              + String(format: "%.1f ms per file overall", times.reduce(0, +) / Double(max(results.count, 1))))
        let reasons = Dictionary(grouping: results.compactMap(\.acoustic), by: \.self).map { "\($0.key.rawValue)=\($0.value.count)" }
        print("acoustic reasons: \(reasons.sorted().joined(separator: " "))")
    }
    if sweep {
        // Invalid files (unreadable, or words that don't do what they expect) stay out, as in the tables above.
        let invalid = Set(results.indices.filter { results[$0].verdict == .invalid })
        printSweep(AcousticSweep.rows(sweepFiles, settings: AcousticSweep.grid(current: current)) { i, heard in
            let entry = entries[i]
            guard !invalid.contains(i) else { return .invalid }
            func outcomes(_ texts: [String]) -> [SpeechOutcome] {
                SpeechBench.outcomes(texts, mode: entry.mode ?? .command, after: entry.after ?? [], frontmost: entry.app,
                                     focused: entry.focused ?? false, grammar: grammar, macros: config.macros)
            }
            return SpeechBench.verdict(expect: entry.expect, reference: outcomes([entry.text]), heard: outcomes(heard))
        }, current: current, realVoice: results.contains(where: \.isRealVoice))
    }
    if let scoresPath {
        do { try (dump.joined(separator: "\n") + "\n").write(toFile: scoresPath, atomically: true, encoding: .utf8) } catch {
            fail("speech-bench: can't write \(scoresPath): \(error.localizedDescription)")
        }
        print("wrote \(dump.count) scored files to \(scoresPath)")
    }
    speculation?.printReport(verbose: verbose)
    print("ran \(results.count) files in \(ms(started.duration(to: .now)) / 1000)s")
    if let speakers {
        await speakers.runSelfSet(SpeakerBench.selfLines(phraseFile), config: config, transcriber: asr, scratch: scratch)
        print("")
        speakers.printReport()
        let speakerPath = (dir as NSString).appendingPathComponent("speaker-bench.json")
        do { try speakers.write(to: speakerPath); print("wrote \(speakerPath)") } catch {
            print("speech-bench: can't write \(speakerPath): \(error.localizedDescription)")
        }
    }

    do {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: URL(fileURLWithPath: jsonPath), options: .atomic)
        print("wrote \(jsonPath)")
    } catch {
        fail("speech-bench: can't write \(jsonPath): \(error.localizedDescription)")
    }
    return 0
}

/// Feeds `clip` alone to a fresh end-of-utterance model in the microphone's 1024-sample pieces, with the replay's
/// trailing silence, and returns when it first marks the end, in ms from `trueEnd` (seconds); nil if it never does.
private func endOfTurnMark(_ clip: [Float], model: any EndOfTurnDetecting, trueEnd: Double, silenceMs: Int) async -> Double? {
    await model.reset()
    let samples = clip + [Float](repeating: 0, count: 24_000 + silenceMs * 16)
    var i = 0
    while i + 1024 <= samples.count {
        i += 1024
        if await model.feed(Array(samples[i - 1024..<i])) { return Double(i) / 16 - trueEnd * 1000 }
    }
    return nil
}

/// Times each call into the end-of-utterance model, as the audio loop waits for it (through its `BoundedDetector`). A
/// call with more than one piece is the first of an utterance (its audio so far).
private actor TimedDetector: EndOfTurnDetecting {
    let model: any EndOfTurnDetecting
    var pieceMs: [Double] = []
    var startMs: [Double] = []
    init(_ model: any EndOfTurnDetecting) { self.model = model }
    func feed(_ samples: [Float]) async -> Bool {
        let t0 = ContinuousClock.now
        let ended = await model.feed(samples)
        let elapsed = t0.duration(to: .now) / .milliseconds(1)
        if samples.count > 1024 { startMs.append(elapsed) } else { pieceMs.append(elapsed) }
        return ended
    }
    func reset() async { await model.reset() }
}

private struct NotInFolder: LocalizedError {
    var errorDescription: String? { "the manifest's file name is not a plain name in the corpus folder" }
}

private func printTable(_ title: String, rows: [(key: String, tally: SpeechTally)]) {
    func pct(_ v: Double?) -> String { v.map { String(format: "%.1f%%", $0 * 100) } ?? "-" }
    func cell(_ s: String, _ width: Int) -> String { s.count >= width ? s + " " : s.padding(toLength: width, withPad: " ", startingAt: 0) }
    let width = max(title.count, rows.map(\.key.count).max() ?? 0) + 2
    print(cell("by \(title)", width + 3) + cell("files", 7) + cell("accuracy", 10) + cell("false acc", 11)
          + cell("to model", 10) + cell("WER", 8) + cell("p50", 8) + "p95")
    for (key, t) in rows {
        let falseAccepts = t.distractors == 0 ? "-" : "\(t.falseAccepts)/\(t.distractors)"
        let toModel = t.commands == 0 ? "-" : pct(t.modelShare)
        print("   " + cell(sanitized(key), width) + cell("\(t.files)", 7) + cell(pct(t.accuracy), 10) + cell(falseAccepts, 11)
              + cell(toModel, 10) + cell(pct(t.wordErrorRate), 8) + cell(LatencyStats.format(t.totalP50Ms), 8)
              + LatencyStats.format(t.totalP95Ms))
    }
    print("")
}

/// The sweep's table: scoring off, the current setting, and the 12 best others by correct files, then the recommendation.
private func printSweep(_ rows: [AcousticSweep.Row], current: AcousticSetting, realVoice: Bool) {
    func pct(_ v: Double) -> String { String(format: "%.1f%%", v * 100) }
    func label(_ s: AcousticSetting?) -> String {
        s.map { String(format: "margin %+.2f  runner-up %.2f  bonus %.0f", $0.transcript, $0.runnerUp, $0.tokenBonus) } ?? "scoring off"
    }
    func line(_ r: AcousticSweep.Row) -> String {
        let mark = r.setting == current ? "* " : "  "
        return mark + label(r.setting).padding(toLength: 42, withPad: " ", startingAt: 0)
            + "correct \(r.correct)/\(r.files) \(pct(r.accuracy))  short \(r.shortCorrect)/\(r.shortFiles) \(pct(r.shortAccuracy))  "
            + "wrong \(r.wrong)  false accepts \(r.falseAccepts)  to model \(r.toModel)"
    }
    print("")
    print("acoustic sweep over \(rows.count - 1) settings (\(realVoice ? "includes a real voice" : "SYNTHETIC voices only: do not retune on these")); * marks the current setting")
    let ranked = rows.filter { $0.setting != nil && $0.setting != current }
        .sorted { $0.correct != $1.correct ? $0.correct > $1.correct : $0.wrong < $1.wrong }
    for r in rows.filter({ $0.setting == nil || $0.setting == current }) + ranked.prefix(12) { print(line(r)) }
    if let best = AcousticSweep.recommend(rows, current: current), let s = best.setting {
        print("recommended: acousticScoring true, acousticMargin \(s.transcript), acousticRunnerUpMargin \(s.runnerUp)"
              + (s.tokenBonus == current.tokenBonus ? "" : ", AcousticChoice.tokenBonus \(s.tokenBonus) (a code change)"))
        print(line(best))
    } else {
        print("recommended: keep acousticScoring false (no setting is more often correct without more wrong commands or false accepts)")
    }
    print("")
}

/// One scored file for calibration: its transcript's score and its best candidates' (by raw score, and with a large
/// token bonus), each with the verdict the file would get if it were acted on. JSON, one line.
private func calibrationLine(_ entry: SpeechCorpusEntry, _ r: AcousticRecord, verdict: (String) -> SpeechVerdict) -> String {
    let scored = r.scored ?? []
    let byRaw = scored.sorted { $0.score.raw > $1.score.raw }.prefix(40)
    let byBonus = scored.sorted { $0.score.raw + 8 * Double($0.score.tokens) > $1.score.raw + 8 * Double($1.score.tokens) }.prefix(40)
    var seen: Set<String> = []
    let top = (byRaw + byBonus).filter { seen.insert($0.candidate.text).inserted && $0.score.raw.isFinite }
    let line: [String: Any] = [
        "file": entry.file, "expect": entry.expect.rawValue, "said": entry.text, "heard": r.heard, "frames": r.frames,
        "transcript": [r.transcriptScore.raw.isFinite ? r.transcriptScore.raw : -1e9, r.transcriptScore.tokens],
        "candidates": top.map { [$0.candidate.text, $0.score.raw, $0.score.tokens, $0.candidate.refused, $0.candidate.source.rawValue,
                                 $0.candidate.outcome, verdict($0.candidate.text).rawValue] as [Any] },
    ]
    let data = (try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])) ?? Data()
    return String(decoding: data, as: UTF8.self)
}
