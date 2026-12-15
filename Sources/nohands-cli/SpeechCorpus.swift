import Foundation
import NoHandsCore
import NoHandsMac
import os

// `make-speech-corpus` renders the phrase list with `say` across voices, rates and noise; `record-corpus` records a
// person reading it. Both write `<dir>/manifest.json`, which `speech-bench` reads.

let defaultPhraseFile = "scripts/speech-corpus.json"
private let corpusVoices = ["Samantha", "Daniel", "Karen", "Moira", "Tessa", "Rishi", "Fred"]
private let corpusRates = [140, 180, 230]
private let corpusNoise: [Int?] = [nil, 20, 10, 5]
private let leadIn = 6_400     // 0.4 s at 16 kHz
private let tail = 32_000      // 2 s

func loadPhrases(_ path: String) -> [SpeechPhrase] {
    do {
        return try JSONDecoder().decode([SpeechPhrase].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    } catch {
        fail("can't read the phrase list \(path): \(error.localizedDescription)")
    }
}

func loadManifest(_ dir: String) throws -> [SpeechCorpusEntry] {
    let url = URL(fileURLWithPath: dir).appendingPathComponent("manifest.json")
    return try JSONDecoder().decode([SpeechCorpusEntry].self, from: Data(contentsOf: url))
}

private func writeManifest(_ entries: [SpeechCorpusEntry], to dir: String) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(entries).write(to: URL(fileURLWithPath: dir).appendingPathComponent("manifest.json"), options: .atomic)
}

/// Each phrase whose own text does not do what its `expect` says, with what it does instead.
func phraseMismatches(_ phrases: [SpeechPhrase], grammar: CommandGrammar, macros: Macros = Macros()) -> [String] {
    phrases.compactMap { p in
        let own = SpeechBench.outcomes([p.text], mode: p.mode ?? .command, after: p.after ?? [], frontmost: p.app,
                                       focused: p.focused ?? false, grammar: grammar, macros: macros)
        guard SpeechBench.verdict(expect: p.expect, reference: own, heard: own) == .invalid else { return nil }
        return "\"\(p.text)\" is listed as \(p.expect.rawValue) but does \(own.map(\.description).joined(separator: ", "))"
    }
}

/// Runs a program with arguments (no shell) and returns its exit status.
private func run(_ tool: String, _ arguments: [String], output: Pipe? = nil) async throws -> Int32 {
    try await withCheckedThrowingContinuation { cont in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = output ?? FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { cont.resume(returning: $0.terminationStatus) }
        do { try process.run() } catch { cont.resume(throwing: error) }
    }
}

private func installedVoices() async throws -> Set<String> {
    let pipe = Pipe()
    _ = try await run("/usr/bin/say", ["-v", "?"], output: pipe)
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return Set(corpusVoices.filter { voice in text.split(separator: "\n").contains { $0.hasPrefix(voice + " ") } })
}

/// `make-speech-corpus <dir> [--phrases <file>] [--copies N]`.
func makeSpeechCorpus(_ args: [String]) async -> Int32 {
    guard let dir = args.first else { usage() }
    var phraseFile = defaultPhraseFile, copies = 2
    var rest = Array(args.dropFirst())
    while !rest.isEmpty {
        guard rest.count >= 2 else { usage() }
        switch rest[0] {
        case "--phrases": phraseFile = rest[1]
        case "--copies": guard let n = Int(rest[1]), (1...10).contains(n) else { usage() }; copies = n
        default: usage()
        }
        rest.removeFirst(2)
    }
    let phrases = loadPhrases(phraseFile)
    for warning in phraseMismatches(phrases, grammar: CommandGrammar()) { print("warning: \(sanitized(warning))") }

    let installed: Set<String>
    do { installed = try await installedVoices() } catch { fail("make-speech-corpus: can't run say: \(error.localizedDescription)") }
    let voices = corpusVoices.filter(installed.contains)
    for missing in corpusVoices where !installed.contains(missing) {
        print("warning: the \(missing) voice is not installed (System Settings > Accessibility > Spoken Content); skipped")
    }
    guard !voices.isEmpty else { fail("make-speech-corpus: none of \(corpusVoices.joined(separator: ", ")) is installed") }

    let plan = SpeechCorpusPlan.renderings(phrases: phrases, voices: voices, rates: corpusRates, noise: corpusNoise, copies: copies)
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("nohands-corpus-\(UUID().uuidString)")
    do {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    } catch { fail("make-speech-corpus: \(error.localizedDescription)") }
    defer { try? FileManager.default.removeItem(at: scratch) }

    let t0 = ContinuousClock.now
    let entries: [SpeechCorpusEntry]
    do {
        entries = try await withThrowingTaskGroup(of: SpeechCorpusEntry.self) { group in
            var out: [SpeechCorpusEntry] = []
            var next = plan.makeIterator()
            func add() {
                guard let r = next.next() else { return }
                group.addTask { try await render(r, scratch: scratch, dir: dir) }
            }
            for _ in 0..<4 { add() }
            while let entry = try await group.next() {
                out.append(entry)
                if out.count % 50 == 0 { print("rendered \(out.count)/\(plan.count)") }
                add()
            }
            return out.sorted { $0.file < $1.file }
        }
        try writeManifest(entries, to: dir)
    } catch {
        fail("make-speech-corpus: \(error.localizedDescription)")
    }
    print("wrote \(entries.count) files and manifest.json to \(dir) in \(ms(t0.duration(to: .now)) / 1000)s "
          + "(\(phrases.count) phrases, \(voices.count) voices, rates \(corpusRates.map(String.init).joined(separator: "/")), "
          + "noise clean/20/10/5 dB)")
    return 0
}

private struct SayFailed: LocalizedError {
    let file: String
    var errorDescription: String? { "say failed for \(file)" }
}

/// One file: `say` to a scratch WAV, read it back at 16 kHz, pad, add noise, write it and return its entry.
private func render(_ r: SpeechCorpusPlan.Rendering, scratch: URL, dir: String) async throws -> SpeechCorpusEntry {
    let raw = scratch.appendingPathComponent(r.file).path
    let status = try await run("/usr/bin/say", ["-v", r.voice, "-r", String(r.rate), "--file-format=WAVE",
                                                "--data-format=LEI16@16000", "-o", raw, "--", r.phrase.text])
    guard status == 0 else { throw SayFailed(file: r.file) }
    let speech = [Float](repeating: 0, count: leadIn) + (try loadSamples16k(path: raw)) + [Float](repeating: 0, count: tail)
    let end = Double(NoiseMixer.speechEnd(speech)) / 16_000
    let samples = r.snr.map { NoiseMixer.mix(speech, snrDB: Double($0), seed: UInt64(r.index)) } ?? speech
    try WAVFile.encode(samples).write(to: URL(fileURLWithPath: dir).appendingPathComponent(r.file))
    return SpeechCorpusEntry(phrase: r.phrase, file: r.file, voice: r.voice, rate: r.rate, snr: r.snr, speechEnd: end)
}

/// `record-corpus <dir> [--phrases <file>] [--only <expect>]`: records the microphone for each phrase not yet in the
/// folder's manifest. Enter starts and stops a recording; `s` skips a phrase, `q` quits. Rerun to continue.
@MainActor func recordCorpus(_ args: [String]) async -> Int32 {
    guard let dir = args.first else { usage() }
    var phraseFile = defaultPhraseFile
    var only: SpeechExpect?
    var rest = Array(args.dropFirst())
    while !rest.isEmpty {
        guard rest.count >= 2 else { usage() }
        switch rest[0] {
        case "--phrases": phraseFile = rest[1]
        case "--only": guard let e = SpeechExpect(rawValue: rest[1]) else { usage() }; only = e
        default: usage()
        }
        rest.removeFirst(2)
    }
    let phrases = loadPhrases(phraseFile)
    var entries: [SpeechCorpusEntry] = []
    if FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent("manifest.json")) {
        do { entries = try loadManifest(dir) } catch { fail("record-corpus: can't read \(dir)/manifest.json: \(error.localizedDescription)") }
    }
    let pending = SpeechCorpusPlan.pendingRecordings(phrases: phrases, recorded: entries, only: only)
    guard !pending.isEmpty else { print("nothing left to record in \(dir)"); return 0 }
    do { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) } catch {
        fail("record-corpus: \(error.localizedDescription)")
    }

    let buffer = OSAllocatedUnfairLock<(on: Bool, samples: [Float])>(initialState: (false, []))
    let mic: MicrophoneCapture
    do {
        mic = try MicrophoneCapture(echoCancellation: false)
        try mic.start { chunk in buffer.withLock { if $0.on { $0.samples += chunk } } }
    } catch {
        fail("record-corpus: can't start the microphone (allow it for your terminal in System Settings > Privacy & Security > Microphone): \(error)")
    }
    defer { mic.stop() }

    print("\(pending.count) phrases to record into \(dir). Say each one as you would to NoHands, then stop.")
    var number = entries.count
    for (i, phrase) in pending.enumerated() {
        let hint = phrase.mode.map { $0 == .command ? "" : " (in \($0.rawValue) mode)" } ?? ""
        print("\n[\(i + 1)/\(pending.count)] say: \(sanitized(phrase.text))\(hint)")
        print("Enter to record, s to skip, q to quit: ", terminator: "")
        let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased()
        if answer == nil || answer == "q" { break }
        if answer == "s" { continue }
        buffer.withLock { $0 = (true, []) }
        print("recording... Enter to stop: ", terminator: "")
        _ = readLine()
        let samples = buffer.withLock { state -> [Float] in state.on = false; return state.samples }
        guard samples.count >= 4_800 else { print("under 0.3 s of audio; not kept"); continue }
        var file: String
        repeat { file = String(format: "%04d-own.wav", number); number += 1 }
        while FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent(file))
        do {
            try WAVFile.encode(samples).write(to: URL(fileURLWithPath: dir).appendingPathComponent(file))
            entries.append(SpeechCorpusEntry(phrase: phrase, file: file, voice: "own", rate: nil, snr: nil, speechEnd: nil))
            try writeManifest(entries, to: dir)
            print("saved \(file)")
        } catch {
            fail("record-corpus: can't write \(file): \(error.localizedDescription)")
        }
    }
    print("\(entries.count) recordings in \(dir)/manifest.json")
    return 0
}
