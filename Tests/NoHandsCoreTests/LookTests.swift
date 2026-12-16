import Foundation
import Testing
@testable import NoHandsCore

/// Plan U3: the phrases reach their change, a number outside 1 to 10 is not a pointer speed, and the neighbours keep
/// their meaning. A grammar with a faster pointer moves further on a bare move.
@Test func pointerAndOverlayLookPhrases() {
    func look(_ c: LookChange) -> [Action] { [.adjustLook(c)] }
    let table: [(String, [Action]?)] = [
        ("pointer faster", look(.pointerFaster)), ("Mouse faster.", look(.pointerFaster)),
        ("pointer slower", look(.pointerSlower)), ("mouse slower", look(.pointerSlower)),
        ("pointer speed five", look(.pointerSpeed(5))), ("mouse speed 10", look(.pointerSpeed(10))),
        ("pointer speed one", look(.pointerSpeed(1))), ("reset pointer speed", look(.resetPointer)),
        ("bigger labels", look(.labelsBigger)), ("larger numbers", look(.labelsBigger)), ("smaller labels", look(.labelsSmaller)),
        ("overlay dimmer", look(.overlayDimmer)), ("dim the overlay", look(.overlayDimmer)),
        ("overlay brighter", look(.overlayBrighter)), ("brighten the overlay", look(.overlayBrighter)),
        ("reset the overlay", look(.resetOverlay)), ("reset overlay", look(.resetOverlay)),
        ("pointer speed eleven", nil), ("pointer speed 0", nil), ("pointer speed", nil), ("pointer speed fast", nil),
        ("move up", [.moveCursor(.relative(dx: 0, dy: -50))]), ("reset zoom", [.pressKey(KeyChord(.zero, [.command]))]),
        ("show numbers", [.showLabels]),
    ]
    for (said, expected) in table { #expect(g.parse(said) == expected, "\(said)") }
    #expect(g.with(moveStepPx: 75).parse("move left") == [.moveCursor(.relative(dx: -75, dy: 0))])
}

/// Each change moves one setting one step and stops at its limit, which the HUD line names; level 5 is today's
/// 50 px step and 100 ms glide; a config's step picks the nearest level.
@Test func lookChangesStepAndStopAtTheirLimits() {
    let s = Look.standard
    // (from, change, to, line)
    let table: [(Look, LookChange, Look, String)] = [
        (s, .pointerFaster, Look(pointerSpeed: 6, labelSize: 12, overlayOpacity: 100), "pointer speed 6"),
        (Look(pointerSpeed: 10, labelSize: 12, overlayOpacity: 100), .pointerFaster, Look(pointerSpeed: 10, labelSize: 12, overlayOpacity: 100), "pointer speed 10 (the limit)"),
        (Look(pointerSpeed: 1, labelSize: 12, overlayOpacity: 100), .pointerSlower, Look(pointerSpeed: 1, labelSize: 12, overlayOpacity: 100), "pointer speed 1 (the limit)"),
        (s, .pointerSpeed(8), Look(pointerSpeed: 8, labelSize: 12, overlayOpacity: 100), "pointer speed 8"),
        (s, .labelsBigger, Look(pointerSpeed: 5, labelSize: 14, overlayOpacity: 100), "labels 14 points"),
        (Look(pointerSpeed: 5, labelSize: 10, overlayOpacity: 100), .labelsSmaller, Look(pointerSpeed: 5, labelSize: 9, overlayOpacity: 100), "labels 9 points"),
        (s, .overlayBrighter, s, "overlay 100 percent (the limit)"),
        (Look(pointerSpeed: 5, labelSize: 12, overlayOpacity: 40), .overlayDimmer, Look(pointerSpeed: 5, labelSize: 12, overlayOpacity: 30), "overlay 30 percent"),
        (Look(pointerSpeed: 9, labelSize: 20, overlayOpacity: 60), .resetOverlay, Look(pointerSpeed: 9, labelSize: 12, overlayOpacity: 100), "overlay reset"),
        (Look(pointerSpeed: 9, labelSize: 20, overlayOpacity: 60), .resetPointer, Look(pointerSpeed: 5, labelSize: 20, overlayOpacity: 60), "pointer speed 5"),
    ]
    for (from, change, to, line) in table {
        let next = from.applying(change)
        #expect(next == to && next.line(after: change, from: from) == line, "\(change)")
    }
    #expect(s.moveStepPx == AppConfig().moveStepPx && s.pointerGlideMs == AppConfig().pointerGlideMs)
    var config = AppConfig()
    for (px, level) in [(50, 5), (80, 6), (1, 1), (2000, 10)] {
        config.moveStepPx = px
        #expect(Look(config: config).pointerSpeed == level, "\(px)")
    }
}

/// A spoken change writes only its keys: every other key, the API key included, stays as it was; a file that is
/// not a JSON object is refused.
@Test func aLookChangeWritesOnlyItsKeys() throws {
    let existing = Data(#"{"anthropicAPIKey":"sk-test","moveStepPx":50,"labelSize":12,"speakFeedback":"all"}"#.utf8)
    let look = Look(pointerSpeed: 7, labelSize: 16, overlayOpacity: 60)
    // (change, the keys that differ afterwards)
    let table: [(LookChange, [String: Int])] = [
        (.pointerFaster, ["moveStepPx": 100, "pointerGlideMs": 50]), (.labelsBigger, ["labelSize": 16]),
        (.overlayDimmer, ["overlayOpacity": 60]), (.resetOverlay, ["labelSize": 16, "overlayOpacity": 60]),
    ]
    for (change, keys) in table {
        let out = try JSONSerialization.jsonObject(with: look.merged(existing: existing, for: change)) as? [String: Any]
        #expect(out?["anthropicAPIKey"] as? String == "sk-test" && out?["speakFeedback"] as? String == "all", "\(change)")
        for (key, value) in keys { #expect(out?[key] as? Int == value, "\(change) \(key)") }
        let untouched = Set(["moveStepPx", "labelSize", "pointerGlideMs", "overlayOpacity"]).subtracting(keys.keys)
        for key in untouched { #expect((out?[key] as? Int) == (key == "moveStepPx" ? 50 : key == "labelSize" ? 12 : nil), "\(change) \(key)") }
    }
    #expect(throws: (any Error).self) { try look.merged(existing: Data("[1]".utf8), for: .labelsBigger) }
    let fresh = try JSONSerialization.jsonObject(with: look.merged(existing: nil, for: .labelsBigger)) as? [String: Any]
    #expect(fresh?.count == 1 && fresh?["labelSize"] as? Int == 16)
}
