import Foundation
import NoHandsCore
import NoHandsMac

// `speech-bench <dir> --enroll <voice> [--system-voice <voice>]` (NH-220): enrolls one `say` voice from the enrollment
// phrases, scores every replayed corpus file against it, and replays the phrase list's `"self": true` lines in the
// system voice as NoHands' own speech. Reports how many files were acted on with speaker verification off and on.
// Synthetic voices are easier to tell apart than people: real rates for family members will be worse.

final class SpeakerBench {
    enum Group: String, Codable { case enrolled, other = "other voice", own = "self" }

    struct Row: Codable {
        var file: String
        var group: Group
        var voice: String
        var seconds: Double
        var score: Float?
        var ownScore: Float?
        /// The class of the first transcript that acted.
        var kind: String
        /// Acted on with no check, with the text check only (self set), and with the speaker check on.
        var actedOff: Bool
        var actedText: Bool
        var actedOn: Bool
    }

    private let enrolledVoice: String
    private let systemVoice: String
    private let print: VoicePrint
    private let ownPrint: [Float]
    private let embedder: SpeakerEmbedder
    private let thresholds: SpeakerThresholds
    private let grammar: CommandGrammar
    private let macros: Macros
    private(set) var rows: [Row] = []
    static let leadIn = 6_400   // the corpus's 0.4 s of silence before the speech
    static let rate = 180

    private init(enrolledVoice: String, systemVoice: String, print: VoicePrint, ownPrint: [Float], embedder: SpeakerEmbedder,
                 thresholds: SpeakerThresholds, grammar: CommandGrammar, macros: Macros) {
        self.enrolledVoice = enrolledVoice
        self.systemVoice = systemVoice
        self.print = print
        self.ownPrint = ownPrint
        self.embedder = embedder
        self.thresholds = thresholds
        self.grammar = grammar
        self.macros = macros
    }

    /// Loads the speaker model, renders the enrollment phrases in `enrolled` and NoHands' sample sentence in `system`.
    static func prepare(enrolled: String, system: String, config: AppConfig, grammar: CommandGrammar,
                        scratch: URL) async throws -> SpeakerBench {
        let embedder = SpeakerEmbedder()
        try await embedder.load()
        var clips: [[Float]] = []
        for (i, phrase) in VoiceEnrollment.phrases.enumerated() {
            clips.append(try await say(phrase, voice: enrolled, to: scratch.appendingPathComponent("enroll-\(i).wav")))
        }
        let print = try await VoiceEnrollment.voicePrint(from: clips, embedder: embedder)
        let sample = try await say("Done. I opened the page and scrolled down to the results.", voice: system,
                                   to: scratch.appendingPathComponent("own.wav"))
        let own = try await embedder.embed(sample)
        return SpeakerBench(enrolledVoice: enrolled, systemVoice: system, print: print, ownPrint: own, embedder: embedder,
                            thresholds: config.speakerThresholds, grammar: grammar, macros: config.macros)
    }

    /// Scores one replayed corpus file: `heard` are the transcripts it released and `outcomes` what each did.
    func score(_ entry: SpeechCorpusEntry, samples: [Float], heard: [String], outcomes: [SpeechOutcome]) async {
        let group: Group = entry.voice == enrolledVoice ? .enrolled : .other
        await add(file: entry.file, group: group, voice: entry.voice, samples: samples, speechEnd: entry.speechEnd,
                  heard: heard, outcomes: outcomes, mode: entry.mode ?? .command, app: entry.app, spoken: nil)
    }

    /// Renders each self line in the system voice, replays it like a corpus file and scores it as NoHands' own speech.
    func runSelfSet(_ lines: [SpeechPhrase], config: AppConfig, transcriber: ParakeetTranscriber, scratch: URL) async {
        for (i, line) in lines.enumerated() {
            let file = String(format: "self-%02d.wav", i)
            do {
                let speech = try await Self.say(line.text, voice: systemVoice, to: scratch.appendingPathComponent(file))
                let samples = [Float](repeating: 0, count: Self.leadIn) + speech + [Float](repeating: 0, count: 32_000)
                let end = Double(Self.leadIn + speech.count) / 16_000
                let mode = line.mode ?? .command
                let report = try await EndpointReplay.run(samples: samples, config: config, transcriber: transcriber,
                                                          mode: mode, realTime: false, trueEnd: end)
                let outcomes = SpeechBench.outcomes(report.emitted, mode: mode, after: line.after ?? [], frontmost: line.app,
                                                    focused: line.focused ?? false, grammar: grammar, macros: macros)
                await add(file: file, group: .own, voice: systemVoice, samples: samples, speechEnd: end, heard: report.emitted,
                          outcomes: outcomes, mode: mode, app: line.app, spoken: line.text)
            } catch {
                Swift.print("\(file): can't replay (\(sanitized(error.localizedDescription))); not scored")
            }
        }
    }

    private func add(file: String, group: Group, voice: String, samples: [Float], speechEnd: Double?, heard: [String],
                     outcomes: [SpeechOutcome], mode: Mode, app: String?, spoken: String?) async {
        // The clip the app would score: the speech with the corpus's lead-in as pre-pad, up to 0.2 s after its end.
        let end = speechEnd.map { min(samples.count, Int(($0 + 0.2) * 16_000)) } ?? samples.count
        let clip = Array(samples[0..<max(end, 0)])
        let seconds = speechEnd.map { max(0, $0 - Double(Self.leadIn) / 16_000) } ?? SpeechSpan.voicedSeconds(clip)
        let embedding = try? await embedder.embed(clip)
        let score = embedding.flatMap(print.score)
        let ownScore = spoken == nil ? nil : embedding.flatMap { VoicePrint.cosine($0, ownPrint) }
        var row = Row(file: file, group: group, voice: voice, seconds: seconds, score: score, ownScore: ownScore, kind: "-",
                      actedOff: false, actedText: false, actedOn: false)
        let line = spoken.map { SpokenLine(text: $0, start: .now - .seconds(5)) }
        for (text, outcome) in zip(heard, outcomes) where outcome.acts || outcome == .stop || outcome == .model {
            let kind = SpeakerRule.commandClass(text, mode: mode, grammar: grammar, frontmost: app)
            if row.kind == "-" { row.kind = "\(kind)" }
            row.actedOff = true
            let echo = SelfEcho.isEcho(transcript: text, utteranceEnd: .now, spoken: line) && kind != .stop
            if !echo { row.actedText = true }
            switch SpeakerRule.verdict(score: score, ownVoiceScore: ownScore, seconds: seconds, kind: kind, thresholds: thresholds) {
            case .accept, .stop: if !echo { row.actedOn = true }
            case .drop: break
            }
        }
        rows.append(row)
    }

    // MARK: - report

    static func bucket(_ seconds: Double) -> String { seconds < 1 ? "under 1 s" : seconds <= 2 ? "1-2 s" : "over 2 s" }

    func printReport() {
        func pct(_ n: Int, _ d: Int) -> String { d == 0 ? "-" : String(format: "%.1f%%", Double(n) / Double(d) * 100) }
        func cell(_ s: String, _ w: Int) -> String { s.count >= w ? s + " " : s.padding(toLength: w, withPad: " ", startingAt: 0) }
        Swift.print("speaker check: enrolled \(enrolledVoice) (\(print.phrases) phrases), system voice \(systemVoice), "
                    + String(format: "thresholds %.2f, short %.2f under %.1f s, confident %.2f, own voice %.2f",
                             thresholds.accept, thresholds.short, thresholds.shortSeconds, thresholds.confident, thresholds.ownVoice))
        Swift.print("synthetic voices are easier to tell apart than people; expect worse with real voices")
        Swift.print(cell("set", 26) + cell("files", 7) + cell("acted off", 11) + cell("acted on", 10) + "rate (on)")
        for group in [Group.enrolled, .other] {
            for b in ["under 1 s", "1-2 s", "over 2 s", "all"] {
                let rs = rows.filter { $0.group == group && (b == "all" || Self.bucket($0.seconds) == b) }
                let off = rs.filter(\.actedOff).count, on = rs.filter(\.actedOn).count
                let rate = group == .enrolled ? "reject \(pct(off - on, off))" : "accept \(pct(on, off))"
                Swift.print(cell("\(group.rawValue) \(b)", 26) + cell("\(rs.count)", 7) + cell("\(off)", 11) + cell("\(on)", 10) + rate)
            }
        }
        let own = rows.filter { $0.group == .own }
        Swift.print("self (\(systemVoice)): \(own.count) lines, acted on with no check \(own.filter(\.actedOff).count), "
                    + "text check \(own.filter(\.actedText).count), text and sound \(own.filter(\.actedOn).count)")
        func percentiles(_ values: [Float]) -> String {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return "-" }
            func at(_ p: Double) -> Float { sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))] }
            return String(format: "p5 %.2f p50 %.2f p95 %.2f", at(0.05), at(0.5), at(0.95))
        }
        for group in [Group.enrolled, .other, .own] {
            for b in ["under 1 s", "1-2 s", "over 2 s"] {
                let scores = rows.filter { $0.group == group && Self.bucket($0.seconds) == b }.compactMap(\.score)
                Swift.print("score vs enrolled, \(group.rawValue) \(b): \(percentiles(scores)) (n=\(scores.count))")
            }
        }
        let ownScores = own.compactMap(\.ownScore)
        Swift.print("score vs own voice, self: \(percentiles(ownScores)) (n=\(ownScores.count))")
    }

    func write(to path: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(rows).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// The phrase list's lines marked `"self": true`.
    static func selfLines(_ path: String) -> [SpeechPhrase] {
        struct Mark: Decodable {
            var mark: Bool?
            enum CodingKeys: String, CodingKey { case mark = "self" }
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let phrases = try? JSONDecoder().decode([SpeechPhrase].self, from: data),
              let marks = try? JSONDecoder().decode([Mark].self, from: data) else { return [] }
        return zip(phrases, marks).filter { $0.1.mark == true }.map(\.0)
    }

    private struct SayFailed: LocalizedError {
        var errorDescription: String? { "say failed" }
    }

    /// `text` spoken by `voice` at the corpus's middle rate, as 16 kHz mono.
    static func say(_ text: String, voice: String, to url: URL) async throws -> [Float] {
        let status: Int32 = try await withCheckedThrowingContinuation { cont in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            process.arguments = ["-v", voice, "-r", String(rate), "--file-format=WAVE", "--data-format=LEI16@16000",
                                 "-o", url.path, "--", text]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { cont.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { cont.resume(throwing: error) }
        }
        guard status == 0 else { throw SayFailed() }
        return try loadSamples16k(path: url.path)
    }
}
