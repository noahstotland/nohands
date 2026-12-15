import Testing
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
    // (case, the log when the walk starts, what happens after it, front app now, now, same screens, how long ago the
    // user's own last key press, click or scroll was (nil: unknown), serves)
    let table: [(String, NoticeLog, (inout NoticeLog) -> Void, Int32?, Int, Bool, Int?, Bool)] = [
        ("quiet, same app", heard(), { _ in }, 7, 1200, true, nil, true),
        ("at the age limit", heard(), { _ in }, 7, 1000 + NoticeLog.keptMaxAgeMs, true, nil, true),
        ("too old", heard(), { _ in }, 7, 1001 + NoticeLog.keptMaxAgeMs, true, nil, false),
        ("a notice since", heard(), { $0.record(.layoutChanged, pid: 7, atMs: 1100) }, 7, 1200, true, nil, false),
        ("a late notice from another app", heard(), { $0.record(.layoutChanged, pid: 9, atMs: 1100) }, 7, 1200, true, nil, true),
        ("another app in front", heard(), { _ in }, 9, 1200, true, nil, false),
        ("followed another app since", heard(), { $0.follow(9) }, 9, 1200, true, nil, false),
        ("other screens", heard(), { _ in }, 7, 1200, false, nil, false),
        ("own input before the walk", heard(), { _ in }, 7, 1200, true, 201, true),
        ("own input since the walk began", heard(), { _ in }, 7, 1200, true, 200, false),
        ("walked before the subscription was in place", { var l = NoticeLog(); l.follow(7); return l }(),
         { $0.listening(); $0.record(.valueChanged, pid: 7, atMs: 0) }, 7, 1200, true, nil, false),
        ("an app never heard from", { var l = NoticeLog(); l.follow(7); l.listening(); return l }(), { _ in }, 7, 1200, true, nil, false),
        ("walked while another app was followed", { var l = heard(); l.follow(9); l.listening(); return l }(),
         { $0.follow(7) }, 7, 1200, true, nil, false),
    ]
    for (name, atWalk, after, front, now, sameScreens, inputAgo, serves) in table {
        let stamp = KeptRead.stamp(atWalk, frontmost: 7, nowMs: 1000)
        var log = atWalk
        after(&log)
        #expect(KeptRead.mayServe(stamp, log: log, frontmost: front, nowMs: now, sameScreens: sameScreens,
                                  inputAgoMs: inputAgo) == serves, "\(name)")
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
