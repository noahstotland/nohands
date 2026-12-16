import Foundation
import NoHandsCore
import os

/// The running Claude token and cost totals. One per process (`shared`), so it survives the resolver being rebuilt
/// when the config or backend changes, and it sees the calls of tasks that were later cancelled. Counts only.
///
/// Three sums (plan H2): the session, the last task (from `startTask`), and today, which is kept in `dayFile`
/// (`~/.config/nohands/claude-usage.json`, mode 600: the local date and counts, no text) so it survives a relaunch,
/// and starts again at local midnight.
public final class ClaudeUsageMeter: Sendable {
    public static let shared = ClaudeUsageMeter(dayFile: ClaudeUsageMeter.defaultDayFile)

    nonisolated public static var defaultDayFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/nohands/claude-usage.json")
    }

    private struct State: Sendable {
        var session = ClaudeUsageTotal()
        var task = ClaudeUsageTotal()
        var day: DailyUsage?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let dayFile: URL?
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    /// `dayFile` nil keeps today in memory only.
    public init(dayFile: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current) {
        self.dayFile = dayFile; self.now = now; self.calendar = calendar
    }

    /// Counts one call that got a 2xx response; a nil usage (no `usage` object) still counts as a call.
    public func record(_ usage: ClaudeUsage?) {
        let key = DailyUsage.dayKey(now(), calendar: calendar)
        let failed = state.withLock { s -> (any Error)? in
            s.session = s.session.adding(usage)
            s.task = s.task.adding(usage)
            var day = current(&s, key)
            day.total = day.total.adding(usage)
            s.day = day
            // Written under the lock (a few hundred bytes), so two calls never land out of order.
            guard let dayFile else { return nil }
            do { try ConfigFile.writePrivateFile(day.encoded, at: dayFile); return nil } catch { return error }
        }
        if let failed { PipelineLog.warning("couldn't save today's Claude usage", detail: "\(failed)") }
    }

    /// A task starts: the task sum begins again.
    public func startTask() { state.withLock { $0.task = ClaudeUsageTotal() } }

    public var total: ClaudeUsageTotal { state.withLock { $0.session } }
    public var task: ClaudeUsageTotal { state.withLock { $0.task } }

    /// Today's sum, read from the day file the first time; zero after local midnight.
    public var today: ClaudeUsageTotal {
        let key = DailyUsage.dayKey(now(), calendar: calendar)
        return state.withLock { s in
            let day = current(&s, key)
            s.day = day
            return day.total
        }
    }

    /// The daily cap's line while today is at `capUSD`, else nil (also with no cap).
    public func dailyCapLine(capUSD: Double?) -> String? {
        guard capUSD != nil else { return nil }
        return ClaudeDailyCap.line(today: today, capUSD: capUSD)
    }

    /// The day held for `key`: the one in memory, else the file's (a missing, unreadable or corrupt file is zero).
    private func current(_ s: inout State, _ key: String) -> DailyUsage {
        if let day = s.day { return day.day == key ? day : DailyUsage(day: key) }
        let data = dayFile.flatMap { (try? ConfigFile.readPrivateFile(at: $0)) ?? nil }
        return DailyUsage.read(data, day: key)
    }
}
