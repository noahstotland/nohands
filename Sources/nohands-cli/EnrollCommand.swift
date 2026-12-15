import Foundation
import NoHandsCore
import NoHandsMac

// `enroll [--files <wav>...] [--out <file>]`, `enroll --delete [--out <file>]`, `enroll --score <wav>... [--out <file>]`
// (NH-220). Without --files it records the microphone for each enrollment phrase. The print goes to
// ~/.config/nohands/voiceprint.json unless --out names another file; the app reads it at launch.

@MainActor func enroll(_ args: [String]) async -> Int32 {
    var files: [String] = [], scores: [String] = []
    var out = VoicePrintStore.defaultURL
    var delete = false
    enum Into { case none, files, scores }
    var into = Into.none
    var rest = args
    while let arg = rest.first {
        rest.removeFirst()
        switch arg {
        case "--files": into = .files
        case "--score": into = .scores
        case "--delete": delete = true; into = .none
        case "--out":
            guard let path = rest.first else { usage() }
            rest.removeFirst()
            out = URL(fileURLWithPath: path)
            into = .none
        default:
            guard !arg.hasPrefix("--") else { usage() }
            switch into {
            case .files: files.append(arg)
            case .scores: scores.append(arg)
            case .none: usage()
            }
        }
    }
    if delete {
        guard files.isEmpty, scores.isEmpty else { usage() }
        do {
            print(try VoicePrintStore.delete(at: out) ? "deleted \(out.path)" : "no voice print at \(out.path)")
        } catch { fail("enroll: can't delete \(out.path): \(error)") }
        return 0
    }
    let embedder = SpeakerEmbedder()
    let t0 = ContinuousClock.now
    do { try await embedder.load() } catch { fail("enroll: can't load the speaker model: \(error)") }
    print("speaker model loaded in \(ms(t0.duration(to: .now))) ms")

    if !scores.isEmpty {
        guard files.isEmpty else { usage() }
        guard let voice = VoicePrintStore.load(from: out) else { fail("enroll: no readable voice print at \(out.path)") }
        for path in scores {
            do {
                let samples = try loadSamples16k(path: path)
                let t = ContinuousClock.now
                let embedding = try await embedder.embed(samples)
                let took = ms(t.duration(to: .now))
                let score = voice.score(embedding).map { String(format: "%.3f", $0) } ?? "n/a"
                print("\(sanitized(path)): score \(score) speech \(String(format: "%.2f", SpeechSpan.voicedSeconds(samples))) s embed \(took) ms")
            } catch {
                print("\(sanitized(path)): can't score (\(sanitized(error.localizedDescription)))")
            }
        }
        return 0
    }

    var clips: [[Float]] = []
    if files.isEmpty {
        print("Read each phrase aloud as you would talk to NoHands. Recording takes \(Int(VoiceEnrollment.clipSeconds)) s per phrase.")
        for (i, phrase) in VoiceEnrollment.phrases.enumerated() {
            print("\n[\(i + 1)/\(VoiceEnrollment.phrases.count)] Enter, then say: \(phrase)", terminator: " ")
            guard readLine() != nil else { return 1 }
            do {
                clips.append(try await VoiceEnrollment.record(seconds: VoiceEnrollment.clipSeconds) { print("recording…") })
            } catch {
                fail("enroll: can't record (allow the microphone for your terminal in System Settings > Privacy & Security > Microphone): \(error)")
            }
        }
    } else {
        for path in files {
            do { clips.append(try loadSamples16k(path: path)) } catch { fail("enroll: can't read \(path): \(error.localizedDescription)") }
        }
    }
    do {
        let voice = try await VoiceEnrollment.voicePrint(from: clips, embedder: embedder)
        try VoicePrintStore.save(voice, to: out)
        print("saved a voice print from \(voice.phrases) phrases to \(out.path) (numbers only, no audio)")
        print("NoHands checks the voice from its next launch; `nohands-cli enroll --delete` or the menu removes it")
    } catch {
        fail("enroll: \(error.localizedDescription)")
    }
    return 0
}
