import Foundation
import NoHandsCore
import NoHandsMac

// `corrections [--file <path>] [--json <out>]` replays the corrections log (NH-267) through the user's vocabulary and
// the grammar as a text regression set; `corrections clear [--file <path>]` deletes the log. Reads and writes only
// files on this Mac; nothing is sent.

@MainActor func corrections(_ args: [String]) -> Int32 {
    var rest = args
    let clear = rest.first == "clear"
    if clear { rest.removeFirst() }
    var url = CorrectionLogStore.defaultURL
    var jsonPath: String?
    while let flag = rest.first {
        rest.removeFirst()
        guard let value = rest.first else { usage() }
        rest.removeFirst()
        switch flag {
        case "--file": url = URL(fileURLWithPath: value)
        case "--json" where !clear: jsonPath = value
        default: usage()
        }
    }
    if clear {
        do { try FileManager.default.removeItem(at: url) } catch let error as CocoaError where error.code == .fileNoSuchFile {
            print("no corrections log at \(url.path)"); return 0
        } catch { fail("corrections: can't delete \(url.path): \(error.localizedDescription)") }
        print("deleted \(url.path)")
        return 0
    }

    let log: CorrectionLog
    do { log = CorrectionLog.decode(try ConfigFile.readPrivateFile(at: url)) } catch {
        fail("corrections: can't read \(url.path): \(error.localizedDescription)")
    }
    guard !log.entries.isEmpty else {
        print("no corrections in \(url.path) (set \"correctionLog\": true in config.json to keep them)")
        return 0
    }
    let config = (try? loadConfig()) ?? AppConfig()
    let grammar = CommandGrammar(config: config.grammarConfig)
    var rows: [[String: String]] = []
    var counts: [CorrectionReplay.Verdict: Int] = [:]
    for c in log.entries.reversed() {
        let verdict = CorrectionReplay.verdict(c, grammar: grammar, vocabulary: config.vocabulary, macros: config.macros)
        counts[verdict, default: 0] += 1
        print("\(verdict.rawValue.uppercased().padding(toLength: 8, withPad: " ", startingAt: 0)) heard \"\(sanitized(c.heard))\" "
              + "meant \"\(sanitized(c.meant))\" (\(c.how.rawValue))")
        rows.append(["heard": c.heard, "meant": c.meant, "how": c.how.rawValue, "verdict": verdict.rawValue,
                     "date": c.date.ISO8601Format()])
    }
    print("\(log.entries.count) corrections: " + CorrectionReplay.Verdict.allCases.map { "\($0.rawValue) \(counts[$0] ?? 0)" }
        .joined(separator: ", "))
    if let jsonPath {
        do {
            let data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
            try? FileManager.default.removeItem(atPath: jsonPath)
            guard FileManager.default.createFile(atPath: jsonPath, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            print("wrote \(jsonPath)")
        } catch { fail("corrections: can't write \(jsonPath): \(error.localizedDescription)") }
    }
    return 0
}
