import Foundation
import NoHandsCore
import NoHandsMac

// `speech-bench <dir> [--real-time] [--json <file>] [--user-config] [--partials on|off] [--end-of-turn on|off|measure]
// [--verbose]`:
// replays every file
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

func speechBench(_ args: [String]) async -> Int32 {
    guard let dir = args.first else { usage() }
    var realTime = false, userConfig = false, verbose = false
    var partials: Bool?
    var endOfTurnFlag: Bool?
    var measureOnly = false
    var enrollVoice: String?, systemVoice = "Samantha", phraseFile = defaultPhraseFile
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
    let grammar = CommandGrammar(config: config.grammarConfig)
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
    print("files=\(entries.count) asr=\(config.asrModelVersion) silenceMs=\(config.silenceMs) earlySilenceMs=\(config.earlySilenceMs) "
          + "mergeWindowMs=\(config.mergeWindowMs) partials=\(config.partialTranscripts ? "on" : "off") shortPauseMs=\(config.shortPauseMs) "
          + "endOfTurn=\(endOfTurn == nil ? "off" : measureOnly ? "measure" : "on") mode=\(realTime ? "real-time" : "fast") config=\(userConfig ? "user" : "defaults") "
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
            report = try await EndpointReplay.run(samples: samples, config: config, transcriber: asr, mode: mode,
                                                  realTime: realTime, trueEnd: entry.speechEnd,
                                                  known: entry.known.map(KnownTargets.init) ?? .none, frontmost: entry.app,
                                                  endOfTurn: measureOnly ? nil : timed)
            heard = report?.emitted ?? []
            if entry.expect == .stop, let ms = report?.fastStopMs { fastStops.append(ms) }
        } catch {
            print("\(sanitized(entry.file)): can't replay (\(sanitized(error.localizedDescription))); not scored")
            replayFailed = true
        }
        let got = outcomes(heard)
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
            asrTotalMs: report?.asrTotalMs ?? 0, audioSeconds: report?.audioSeconds ?? 0)
        result.cutOff = report?.cutOff ?? false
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
