import Foundation
import NoHandsCore
import NoHandsMac

/// `eval <name-eval.json> [--speech VOICES] [--no-hints]` (plan P2): each request that names a person goes through the
/// router and is resolved against the fixture's contacts as the app does (`NameOutcome.of`), and the result is
/// counted as right, a wrong recipient, a needless question or not routed. Text runs route `heard` (a recorded
/// misreading) or `say`. With `--speech`, `say` is spoken by each macOS voice listed, transcribed by Parakeet, and the
/// recipient fixed by sound against the contacts (`NameRescorer`) before routing; `--no-hints` leaves out the fix and
/// the router's `Unsure:` line, for the before numbers. Sends nothing.
func runNameEval(_ fixture: NameFixture, runner: any PromptRunning, speech: [String]?, hints: Bool,
                 record: (Bool, Int, [String]) -> Void) async throws {
    let records = fixture.contacts.map(\.record)
    let names = HeardNames.known(contacts: records)
    var asr: ParakeetTranscriber?
    var rescorer: NameRescorer?
    if speech != nil {
        asr = try await ParakeetTranscriber(version: AppConfig().asrModelVersion)
        if hints {
            let scorer = try await AcousticScorer()
            rescorer = NameRescorer(scorer: { scorer }, names: { names })
        }
    }
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("nohands-names-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    var counts: [NameScore: Int] = [:]
    var misread = (before: 0, after: 0, named: 0), fixMs: [Double] = []
    for (n, c) in fixture.cases.enumerated() {
        for voice in speech ?? [""] {
            var text = c.heard ?? c.say
            var unsure: String?
            var note = ""
            if let asr {
                let file = scratch.appendingPathComponent("\(n).wav").path
                guard try await run("/usr/bin/say", ["-v", voice, "--file-format=WAVE", "--data-format=LEI16@16000", "-o", file, "--", c.say]) == 0
                else { fail("eval: say failed for voice \(voice)") }
                let audio = [Float](repeating: 0, count: 4_000) + (try loadSamples16k(path: file)) + [Float](repeating: 0, count: 4_000)
                let heard = try await asr.heard(audio)
                text = heard.text
                let expected = fixture.contacts.first { $0.id == c.expect }
                let slotRight = { (t: String) -> Bool in
                    guard let e = expected else { return false }
                    return HeardNames.recipient(of: t, is: e.given) || HeardNames.recipient(of: t, is: e.nickname ?? "")
                }
                if expected != nil { misread.named += 1; if !slotRight(text) { misread.before += 1 } }
                note = "  heard \"\(sanitized(text))\" [\(heard.confidences(for: text).map { String(format: "%.2f", $0.confidence) }.joined(separator: " "))]"
                if let rescorer {
                    let out = await rescorer.fix(text, heard: heard, audio: audio)
                    fixMs.append(out.ms)
                    if out.text != text { note += " -> \"\(sanitized(out.text))\"" }
                    if let v = out.verdict { note += String(format: " (%@ gain %.1f lead %.1f)", v.reason.rawValue, v.gain ?? .nan, v.lead ?? .nan) }
                    text = out.text
                    unsure = out.unsure.flatMap { UnsureWord.line([$0], said: text) }
                    if let unsure { note += "  \(unsure)" }
                }
                if expected != nil, !slotRight(text) { misread.after += 1 }
            }
            let request = RouterRequest(say: text, app: "Finder", candidates: [], unsure: unsure)
            let t0 = ContinuousClock.now
            var call: SkillCall?
            do {
                switch RouterStep.from(try request.decode(try await runner.run(request.prompt))) {
                case .runSkill(let c): call = c
                case .write(_, _, let c): call = c
                default: call = nil
                }
            } catch { call = nil }
            let elapsed = ms(t0.duration(to: .now))
            let outcome = NameOutcome.of(call, said: text, contacts: records)
            let score = NameScore.of(outcome, expect: c.expect)
            counts[score, default: 0] += 1
            record(score == .right, elapsed, c.tags)
            let got = call.map { "\($0.name) recipient=\"\(sanitized($0.text("recipient") ?? ""))\"" } ?? "no send"
            print("\(score == .right ? "PASS" : "FAIL") \(elapsed)ms  \(voice.isEmpty ? "" : "[\(voice)] ")\(sanitized(speech == nil ? c.heard ?? c.say : c.say))  -> \(got) \(outcome) [\(score.rawValue)]\(note)")
        }
    }
    print("  " + NameScore.allCases.map { "\($0.rawValue) \(counts[$0] ?? 0)" }.joined(separator: ", "))
    if speech != nil {
        let sorted = fixMs.sorted()
        let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
        print("  names misread by the recognizer \(misread.before)/\(misread.named), after the fix \(misread.after)/\(misread.named)"
              + (hints ? String(format: ", fix p95 %.0f ms", p95) : ""))
    }
}
