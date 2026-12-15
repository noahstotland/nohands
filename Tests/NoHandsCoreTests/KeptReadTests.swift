import Testing
import CoreGraphics
@testable import NoHandsCore

@Test func keptReadServesASpokenLookupOnlyWhileNothingCanHaveChanged() {
    // A log following pid 7, subscribed, that has heard from it; the walk is stamped at 1000.
    func heard() -> NoticeLog {
        var log = NoticeLog()
        log.follow(7)
        log.listening()
        log.record(.valueChanged, pid: 7, atMs: 0)
        return log
    }
    // (case, the log when the walk starts, what happens after it, front app now, now, same screens, serves)
    let table: [(String, NoticeLog, (inout NoticeLog) -> Void, Int32?, Int, Bool, Bool)] = [
        ("quiet, same app", heard(), { _ in }, 7, 1200, true, true),
        ("at the age limit", heard(), { _ in }, 7, 1000 + NoticeLog.keptMaxAgeMs, true, true),
        ("too old", heard(), { _ in }, 7, 1001 + NoticeLog.keptMaxAgeMs, true, false),
        ("a notice since", heard(), { $0.record(.layoutChanged, pid: 7, atMs: 1100) }, 7, 1200, true, false),
        ("a late notice from another app", heard(), { $0.record(.layoutChanged, pid: 9, atMs: 1100) }, 7, 1200, true, true),
        ("another app in front", heard(), { _ in }, 9, 1200, true, false),
        ("followed another app since", heard(), { $0.follow(9) }, 9, 1200, true, false),
        ("other screens", heard(), { _ in }, 7, 1200, false, false),
        ("walked before the subscription was in place", { var l = NoticeLog(); l.follow(7); return l }(),
         { $0.listening(); $0.record(.valueChanged, pid: 7, atMs: 0) }, 7, 1200, true, false),
        ("an app never heard from", { var l = NoticeLog(); l.follow(7); l.listening(); return l }(), { _ in }, 7, 1200, true, false),
        ("walked while another app was followed", { var l = heard(); l.follow(9); l.listening(); return l }(),
         { $0.follow(7) }, 7, 1200, true, false),
    ]
    for (name, atWalk, after, front, now, sameScreens, serves) in table {
        let stamp = KeptRead.stamp(atWalk, frontmost: 7, nowMs: 1000)
        var log = atWalk
        after(&log)
        #expect(KeptRead.mayServe(stamp, log: log, frontmost: front, nowMs: now, sameScreens: sameScreens) == serves, "\(name)")
    }
}

@Test func onlyOverlayAndStateActionsLeaveTheKeptReadStanding() {
    let table: [(Action, Bool)] = [
        (.showLabels, true), (.hideOverlay, true), (.showGrid, true), (.zoomGrid(3), true), (.setMode(.dictation), true),
        (.setSpokenFeedback(.off), true),
        (.click(.element(named: "Save"), button: .left, count: 1), false), (.scroll(.down, amount: 3), false),
        (.pressKey(KeyChord(.pageDown)), false), (.typeText("a"), false), (.moveCursor(.element(named: "Save")), false),
        (.openApp("Notes"), false), (.wait(ms: 500), false),
    ]
    for (action, stands) in table { #expect(KeptRead.stands(after: action) == stands, "\(action)") }
}

@Test func aClickOnTheKeptReadReadsAgainUnlessTheRecheckConfirmedIt() {
    let table: [(ClickChoice?, Bool)] = [
        (.click(CGPoint(x: 5, y: 5)), false), (.press, false),
        (.fail(ClickCheck.gone), true), (.fail(ClickCheck.covered), true), (nil, true),
    ]
    for (choice, again) in table { #expect(KeptRead.mustReadAgain(choice) == again, "\(String(describing: choice))") }
}
