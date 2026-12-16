import Testing
import Foundation
import CoreGraphics
@testable import NoHandsCore

/// A 288 by 192 luma frame (12 by 8 tiles of 24 px) with light boxes drawn on a dark screen.
private func thumb(_ boxes: [CGRect]) -> LumaThumb {
    let (w, h) = (288, 192)
    var px = [UInt8](repeating: 40, count: w * h)
    for b in boxes { for y in Int(b.minY)..<Int(b.maxY) { for x in Int(b.minX)..<Int(b.maxX) { px[y * w + x] = 220 } } }
    return LumaThumb(width: w, height: h, luma: Data(px))
}

private let button = CGRect(x: 48, y: 96, width: 72, height: 24)        // where the click aimed
private let pressed = CGRect(x: 48, y: 96, width: 72, height: 24)       // the button lit up
private let clock = CGRect(x: 240, y: 0, width: 40, height: 16)         // the menu bar clock ticking
private let banner = CGRect(x: 192, y: 24, width: 90, height: 48)       // another app's notification
private let caret = CGRect(x: 60, y: 100, width: 2, height: 16)         // a caret blinking inside the button

/// Plan V4: a click is confirmed only on evidence where it aimed; no change, or a change elsewhere, is never success.
@Test func anActionIsConfirmedOnlyByEvidenceWhereItAimed() {
    let busyAtButton = FrameDiff.changes(thumb([]), thumb([pressed]))!.tiles
    // (case, evidence, verdict)
    let rows: [(String, ActionEvidence, ActionVerdict)] = [
        ("nothing changed", ActionEvidence(before: thumb([]), after: thumb([]), region: button), .noEffect(ActionCheck.noEffectLine)),
        ("the clock ticked", ActionEvidence(before: thumb([]), after: thumb([clock]), region: button), .noEffect(ActionCheck.noEffectLine)),
        ("a notification came in", ActionEvidence(before: thumb([]), after: thumb([banner]), region: button), .noEffect(ActionCheck.noEffectLine)),
        ("a caret blinked where it aimed", ActionEvidence(before: thumb([]), after: thumb([caret]), region: button), .noEffect(ActionCheck.noEffectLine)),
        ("it keeps changing there anyway", ActionEvidence(before: thumb([]), after: thumb([pressed]), busy: busyAtButton, region: button),
         .noEffect(ActionCheck.noEffectLine)),
        ("the button changed", ActionEvidence(before: thumb([]), after: thumb([pressed]), region: button),
         .confirmed("confirmed: the screen changed where it aimed")),
        ("a value notice the app also sends by itself", ActionEvidence(before: thumb([]), after: thumb([]), region: button,
                                                                      notices: [.valueChanged], background: [.valueChanged]),
         .noEffect(ActionCheck.noEffectLine)),
        ("the app opened a sheet", ActionEvidence(before: thumb([]), after: thumb([]), region: button, notices: [.sheetCreated],
                                                 background: [.valueChanged]), .confirmed("confirmed: the app reported a sheet")),
        ("its expectation is met", ActionEvidence(expectation: .met), .confirmed("confirmed: the expected screen is showing")),
        ("no frames, nothing heard", ActionEvidence(region: button), .unknown),
        ("no place to look", ActionEvidence(before: thumb([]), after: thumb([])), .unknown),
        ("a missed expectation is not confirmation", ActionEvidence(expectation: .missed("x")), .unknown),
    ]
    for (name, evidence, want) in rows { #expect(ActionCheck.verdict(evidence) == want, "\(name)") }
}

/// Plan V4: a surface no action of the agent explains interrupts; the agent's own sheet, an action running, an old
/// notice or a run of interrupts does not.
@Test func onlyASurfaceNoActionExplainsIsASurprise() {
    let sheet = NoticeEvent(notice: .sheetCreated, atMs: 10_000)
    // (case, events, last action ended, it had an expect, acting, app in front at the start and now, in a row, surprise)
    let rows: [(String, [NoticeEvent], Int?, Bool, Bool, (Int32, Int32), Int, Bool)] = [
        ("a sheet while the model thinks", [sheet], nil, false, false, (1, 1), 0, true),
        ("the sheet the last click opened", [sheet], 9_000, false, false, (1, 1), 0, false),
        ("a slow sheet after a click that expected it", [sheet], 6_000, true, false, (1, 1), 0, false),
        ("a slow sheet after a click that expected nothing", [sheet], 6_000, false, false, (1, 1), 0, true),
        ("while an action runs", [sheet], nil, false, true, (1, 1), 0, false),
        ("a layout change only", [NoticeEvent(notice: .layoutChanged, atMs: 10_000)], nil, false, false, (1, 1), 0, false),
        ("a sheet already on the turn's screen", [NoticeEvent(notice: .sheetCreated, atMs: 8_000)], nil, false, false, (1, 1), 0, false),
        ("another app came to the front", [], nil, false, false, (1, 2), 0, true),
        ("the app the last click opened", [], 9_500, false, false, (1, 2), 0, false),
        ("after two interrupts in a row", [sheet], nil, false, false, (1, 2), Surprise.maxInARow, false),
    ]
    for (name, events, ended, expected, acting, front, inARow, surprise) in rows {
        let line = Surprise.line(events: events, sinceMs: 8_000, nowMs: 10_100, lastActionEndMs: ended, expected: expected,
                                 acting: acting, frontAtStart: front.0, frontNow: front.1, frontName: "Mail", app: "Safari",
                                 inARow: inARow, inTask: 0)
        #expect((line != nil) == surprise, "\(name): \(line ?? "nil")")
    }
    #expect(Surprise.line(events: [sheet], sinceMs: 8_000, nowMs: 10_100, lastActionEndMs: nil, acting: false, frontAtStart: 1,
                          frontNow: 1, frontName: nil, app: "Safari", inARow: 0, inTask: 0)
            == "While you were thinking, a sheet or dialog opened in \"Safari\".")
}
