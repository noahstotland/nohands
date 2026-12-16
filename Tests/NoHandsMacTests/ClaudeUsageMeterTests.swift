import Testing
import Foundation
import os
import NoHandsCore
@testable import NoHandsMac

@Test func todaysTotalSurvivesARelaunchInAPrivateFileAndStartsAgainAtMidnight() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nohands-meter-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("claude-usage.json")
    let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_797_000_000))
    let call = ClaudeUsage(inputTokens: 1_000_000, cacheReadTokens: 0, cacheWriteTokens: 0, model: "claude-opus-5-5")   // $4

    let first = ClaudeUsageMeter(dayFile: file, now: { clock.withLock { $0 } })
    first.record(call)
    first.startTask()
    first.record(call)
    #expect(first.task.calls == 1 && first.today.calls == 2 && first.dailyCapLine(capUSD: 8) != nil && first.dailyCapLine(capUSD: nil) == nil)
    let mode = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int)
    #expect(mode & 0o777 == 0o600)

    // A relaunch reads today back; its session starts empty.
    let second = ClaudeUsageMeter(dayFile: file, now: { clock.withLock { $0 } })
    #expect(second.today.dollars == 8 && second.total.calls == 0)
    // A day later the total starts again, in memory and in the file.
    clock.withLock { $0 = $0.addingTimeInterval(86_400) }
    #expect(second.today.calls == 0 && second.dailyCapLine(capUSD: 1) == nil)
    second.record(call)
    #expect(ClaudeUsageMeter(dayFile: file, now: { clock.withLock { $0 } }).today.calls == 1)

    // A corrupt file reads as zero and is replaced by the next call.
    try Data("{oops".utf8).write(to: file)
    let third = ClaudeUsageMeter(dayFile: file, now: { clock.withLock { $0 } })
    #expect(third.today.calls == 0)
    third.record(call)
    #expect(ClaudeUsageMeter(dayFile: file, now: { clock.withLock { $0 } }).today.calls == 1)
}
