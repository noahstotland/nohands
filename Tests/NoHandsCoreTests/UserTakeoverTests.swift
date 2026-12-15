import CoreGraphics
import Testing
@testable import NoHandsCore

@Test func userTakeoverCountsOnlyTheUsersOwnInput() {
    // The watch started at t=100 with the pointer at (50, 50); every poll is at t=110.
    let start = TakeoverStart(at: 100, pointer: CGPoint(x: 50, y: 50))
    let here = CGPoint(x: 50, y: 50)
    let table: [(name: String, ages: [InputKind: Double], pointer: CGPoint?, own: OwnInput, expected: TakeoverReason?)] = [
        ("nothing since the start", [.key: 20, .button: 30, .scroll: 11], here, OwnInput(), nil),
        ("a key press", [.key: 0.1], here, OwnInput(), .key),
        ("a click", [.button: 2], here, OwnInput(), .button),
        ("a scroll", [.scroll: 0.5], here, OwnInput(), .scroll),
        ("NoHands's own key", [.key: 0.1], here, OwnInput(lastPost: [.key: 109.85]), nil),
        ("a key long after NoHands's", [.key: 0.1], here, OwnInput(lastPost: [.key: 109]), .key),
        ("NoHands's own click a moment early", [.button: 0.04], here, OwnInput(lastPost: [.button: 109.98]), nil),
        ("own keys do not hide a click", [.button: 0.1], here, OwnInput(lastPost: [.key: 109.9]), .button),
        ("pointer within the slack", [:], CGPoint(x: 55, y: 55), OwnInput(), nil),
        ("pointer moved by hand", [:], CGPoint(x: 80, y: 50), OwnInput(), .pointer),
        ("pointer where NoHands put it", [:], CGPoint(x: 300, y: 200),
         OwnInput(pointer: CGPoint(x: 300, y: 200), pointerAt: 105), nil),
        ("pointer moved off NoHands's spot", [:], CGPoint(x: 330, y: 200),
         OwnInput(pointer: CGPoint(x: 300, y: 200), pointerAt: 105), .pointer),
        ("NoHands still gliding", [:], CGPoint(x: 330, y: 200),
         OwnInput(pointer: CGPoint(x: 300, y: 200), pointerAt: 109.9), nil),
        ("a move from before the start is not expected", [:], CGPoint(x: 300, y: 200),
         OwnInput(pointer: CGPoint(x: 300, y: 200), pointerAt: 90), .pointer),
        ("pointer unknown", [:], nil, OwnInput(), nil),
    ]
    for row in table {
        let sample = TakeoverSample(now: 110, ages: row.ages, pointer: row.pointer)
        #expect(UserTakeover.detect(sample, own: row.own, start: start) == row.expected, "\(row.name)")
    }
}
