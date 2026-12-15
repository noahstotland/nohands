import Testing
@testable import NoHandsCore

@Test func settleVerdictFollowsTheAppsNotices() {
    // quiet 150, grace 300, limit 3000; the wait began at 1000. Notices: times that count (some during the action).
    let settle = NoticeSettle(quietMs: 150, limitMs: 3000)
    let table: [(notices: [Int], now: Int, notifies: Bool, expected: SettleVerdict)] = [
        ([], 1000, false, .poll),                          // an app never heard from: poll as before
        ([], 3900, false, .poll),
        ([], 1000, true, .wait(untilMs: 1300)),            // heard before, nothing yet: wait out the grace
        ([], 1299, true, .wait(untilMs: 1300)),
        ([], 1300, true, .nothingChanged),
        ([1020], 1100, true, .wait(untilMs: 1170)),        // wait for 150 ms of quiet after the newest notice
        ([1020], 1170, true, .readNow),
        ([1020, 1150, 1100], 1200, true, .wait(untilMs: 1300)),
        ([800], 1000, true, .wait(untilMs: 1150)),         // sent while the action ran: quiet counts from the start
        ([800], 1150, true, .readNow),
        ([800], 1150, false, .readNow),                    // a first notice counts even before the app was known
        ([3950], 3960, true, .wait(untilMs: 4000)),        // a storm is cut at the limit
        ([3990], 4000, true, .readNow),
    ]
    for (notices, now, notifies, expected) in table {
        #expect(settle.verdict(startMs: 1000, notices: notices, nowMs: now, appNotifies: notifies) == expected,
                "\(notices) at \(now)")
    }
    // A limit shorter than the grace ends the wait at the limit.
    #expect(NoticeSettle(quietMs: 150, limitMs: 100).verdict(startMs: 0, notices: [], nowMs: 100, appNotifies: true) == .nothingChanged)
}

@Test func keptReadIsDroppedByEveryNoticeAndByAnAppSwitch() {
    var base = NoticeLog()
    base.follow(7)
    base.listening()
    base.record(.valueChanged, pid: 7, atMs: 0)            // the app is one that notifies
    let stamp = KeptStamp(pid: 7, generation: base.generation, atMs: 100)
    #expect(base.mayReuse(stamp, frontmost: 7, nowMs: 200))
    for notice in ScreenNotice.allCases {
        var log = base
        log.record(notice, pid: 7, atMs: 150)
        #expect(!log.mayReuse(stamp, frontmost: 7, nowMs: 200), "\(notice)")
    }
    let cases: [(String, (inout NoticeLog) -> Void, Int32, Int, Bool)] = [
        ("another app followed", { $0.follow(9) }, 9, 200, false),
        ("back to the first app", { $0.follow(9); $0.follow(7) }, 7, 200, false),
        ("another app in front", { _ in }, 9, 200, false),
        ("too old", { _ in }, 7, 100 + NoticeLog.keptMaxAgeMs + 1, false),
        ("a late notice from another pid", { $0.record(.layoutChanged, pid: 9, atMs: 150) }, 7, 200, true),
        ("following the same app again", { $0.follow(7) }, 7, 200, true),
    ]
    for (name, change, front, now, expected) in cases {
        var log = base
        change(&log)
        #expect(log.mayReuse(stamp, frontmost: front, nowMs: now) == expected, "\(name)")
    }
    // An app that never sent a notice never bumps the generation, so its walk is never reused.
    var silent = NoticeLog()
    silent.follow(7)
    silent.listening()
    #expect(!silent.mayReuse(KeptStamp(pid: 7, generation: silent.generation, atMs: 0), frontmost: 7, nowMs: 1))
    // An app heard before whose subscription is not in place (yet) is not one that notifies: its silence means nothing.
    var again = base
    again.follow(9); again.follow(7)
    #expect(!again.notifies(7))
    again.listening()
    #expect(again.notifies(7))
}

@Test func keptReadIsNeverReusedAfterAScroll() {
    let table: [([Action], Bool)] = [
        ([.click(.label(3), button: .left, count: 1)], true),
        ([.typeText("hi")], true),
        ([.pressKey(KeyChord(.pageDown))], false),
        ([.click(.label(3), button: .left, count: 1), .scroll(.down, amount: 3)], false),
        ([.scrollTo(.label(2))], false),
        ([.findOnPage("price", movePointer: false)], false),
    ]
    for (actions, expected) in table { #expect(NoticeSettle.mayReuse(after: actions) == expected, "\(actions)") }
}
