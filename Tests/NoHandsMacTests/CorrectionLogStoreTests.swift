import Foundation
import Testing
import NoHandsCore
@testable import NoHandsMac

/// Off by default nothing is written; on, a correction lands in an owner-only file (NH-267).
@MainActor @Test func correctionsAreWrittenOnlyWhenTurnedOnAndOnlyForTheOwner() async throws {
    let t0 = Date()
    let misheard = CommandLogEntry(date: t0, phrase: "close tap", resolver: .grammar, steps: [],
                                   outcome: .failed("no element named tap"), durationMs: 300)
    let repeated = CommandLogEntry(date: t0.addingTimeInterval(2), phrase: "close tab", resolver: .grammar, steps: [],
                                   outcome: .done, durationMs: 300)
    for on in [false, true] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nohands-\(UUID().uuidString)/corrections.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = on ? CorrectionLogStore(url: url, isRecording: true) : CorrectionLogStore(url: url)
        store.observe(misheard)
        store.observe(repeated)
        await store.flushed()
        #expect(FileManager.default.fileExists(atPath: url.path) == on)
        guard on else { continue }
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let saved = CorrectionLog.decode(try Data(contentsOf: url)).entries
        #expect(saved.map { [$0.heard, $0.meant] } == [["close tap", "close tab"]])
    }
}
