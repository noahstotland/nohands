import CoreGraphics
import Testing
@testable import NoHandsCore

@Test func typingStopsWhenTheFocusChanges() {
    let mail = FocusSnapshot(pid: 7, app: "Mail", element: 1)
    let table: [(name: String, now: FocusSnapshot, element: Bool, expected: String?)] = [
        ("same", mail, true, nil),
        ("another app", FocusSnapshot(pid: 9, app: "Safari", element: 1), false, "Safari is in front now"),
        ("another element between pieces", FocusSnapshot(pid: 7, app: "Mail", element: 2), true, FocusCheck.focusMoved),
        ("another element across actions", FocusSnapshot(pid: 7, app: "Mail", element: 2), false, nil),
        ("unknown app", FocusSnapshot(pid: nil, app: nil, element: nil), true, nil),
    ]
    for row in table {
        #expect(FocusCheck.failure(aimed: mail, now: row.now, checkElement: row.element) == row.expected, "\(row.name)")
    }
}

@Test func clicksGoWhereTheElementIsNowOrFallBack() {
    let screens = [CGRect(x: 0, y: 0, width: 1000, height: 800)]
    let moved = CGRect(x: 100, y: 200, width: 40, height: 20)
    let table: [(name: String, recheck: ElementRecheck, button: MouseButton, count: Int, expected: ClickChoice)] = [
        ("moved", .init(live: moved, hit: .target, pressable: true), .left, 1, .click(CGPoint(x: 120, y: 210))),
        ("ancestor on top", .init(live: moved, hit: .ancestor, pressable: false), .left, 1, .click(CGPoint(x: 120, y: 210))),
        ("no answer", .init(live: moved, hit: .unknown, pressable: false), .right, 1, .click(CGPoint(x: 120, y: 210))),
        ("covered, pressable", .init(live: moved, hit: .other, pressable: true, title: "Save"), .left, 1, .press),
        ("covered, no press action", .init(live: moved, hit: .other, pressable: false, title: "Save"), .left, 1, .fail(ClickCheck.covered)),
        ("covered, right click", .init(live: moved, hit: .other, pressable: true, title: "Save"), .right, 1, .fail(ClickCheck.covered)),
        ("covered, double click", .init(live: moved, hit: .other, pressable: true, title: "Save"), .left, 2, .fail(ClickCheck.covered)),
        ("covered, title changed", .init(live: moved, hit: .other, pressable: true, title: "Delete"), .left, 1, .fail(ClickCheck.covered)),
        ("covered, title unreadable", .init(live: moved, hit: .other, pressable: true), .left, 1, .fail(ClickCheck.covered)),
        ("covered by another app", .init(live: moved, hit: .otherApp, pressable: true, title: "Save"), .left, 1, .fail(ClickCheck.covered)),
        ("its app not in front", .init(live: moved, hit: .other, pressable: true, title: "Save", inFrontApp: false), .left, 1,
         .fail(ClickCheck.covered)),
        ("off screen", .init(live: CGRect(x: 2000, y: 0, width: 10, height: 10), hit: .unknown, pressable: true, title: "Save"), .left, 1, .press),
        ("gone", .init(live: nil, hit: .unknown, pressable: false), .left, 1, .fail(ClickCheck.gone)),
    ]
    for row in table {
        #expect(ClickCheck.choose(row.recheck, title: "Save", button: row.button, count: row.count, screens: screens) == row.expected, "\(row.name)")
    }
    // pressFirst (NH-387): a press-ready element in plain view is pressed; anything else clicks as before.
    let pressFirst: [(name: String, recheck: ElementRecheck, button: MouseButton, count: Int, expected: ClickChoice)] = [
        ("in view, pressable", .init(live: moved, hit: .target, pressable: true, title: "Save"), .left, 1, .press),
        ("in view, no press action", .init(live: moved, hit: .target, pressable: false, title: "Save"), .left, 1, .click(CGPoint(x: 120, y: 210))),
        ("in view, right click", .init(live: moved, hit: .target, pressable: true, title: "Save"), .right, 1, .click(CGPoint(x: 120, y: 210))),
        ("in view, double click", .init(live: moved, hit: .target, pressable: true, title: "Save"), .left, 2, .click(CGPoint(x: 120, y: 210))),
        ("in view, title changed", .init(live: moved, hit: .target, pressable: true, title: "Delete"), .left, 1, .click(CGPoint(x: 120, y: 210))),
        ("its app not in front", .init(live: moved, hit: .unknown, pressable: true, title: "Save", inFrontApp: false), .left, 1,
         .click(CGPoint(x: 120, y: 210))),
        ("covered by another app", .init(live: moved, hit: .otherApp, pressable: true, title: "Save"), .left, 1, .fail(ClickCheck.covered)),
    ]
    for row in pressFirst {
        #expect(ClickCheck.choose(row.recheck, title: "Save", button: row.button, count: row.count, screens: screens, pressFirst: true)
                == row.expected, "pressFirst: \(row.name)")
    }
}

@Test func scrollsGoToTheFocusedWindow() {
    let window = CGRect(x: 100, y: 100, width: 400, height: 300)
    let table: [(pointer: CGPoint?, window: CGRect?, expected: CGPoint?)] = [
        (CGPoint(x: 200, y: 200), window, nil),
        (CGPoint(x: 900, y: 200), window, CGPoint(x: 300, y: 250)),
        (nil, window, CGPoint(x: 300, y: 250)),
        (CGPoint(x: 900, y: 200), nil, nil),
    ]
    for row in table { #expect(ScrollAim.point(pointer: row.pointer, window: row.window) == row.expected, "\(String(describing: row.pointer))") }
}

@Test func pointerGlidesEndOnTheTarget() {
    let to = CGPoint(x: 100, y: 0)
    let table: [(from: CGPoint?, ms: Int, count: Int)] = [
        (.zero, 100, 12), (.zero, 0, 1), (nil, 100, 1), (CGPoint(x: 99.5, y: 0), 100, 1),
    ]
    for row in table {
        let path = PointerGlide.path(from: row.from, to: to, durationMs: row.ms)
        #expect(path.count == row.count && path.last == to, "\(String(describing: row.from)) \(row.ms)")
        #expect(zip(path, path.dropFirst()).allSatisfy { $0.x <= $1.x }, "never backs up")
    }
}

@Test func aMovedElementIsFollowedOnlyWhenItsTitleIsUnique() {
    func e(_ title: String, _ role: String = "AXButton") -> UIElementInfo { UIElementInfo(id: 0, frame: .zero, title: title, role: role) }
    let table: [(UIElementInfo, [UIElementInfo], Bool)] = [
        (e("Save"), [e("Save"), e("Cancel")], true),
        (e("Reply"), [e("Reply"), e("Reply")], false),
        (e("Reply"), [e("Reply"), e("Reply", "AXLink")], true),
        (e(""), [e("")], false),
    ]
    for (element, seen, expected) in table { #expect(ClickCheck.mayFollowMove(element, among: seen) == expected, "\(element.title)") }
}

@Test func aRecheckedElementIsAimedAtWhereItShows() {
    let window = CGRect(x: 0, y: 100, width: 800, height: 600)
    let walked = CGRect(x: 10, y: 100, width: 100, height: 20)   // the walk kept the part below the toolbar
    let table: [(name: String, full: CGRect, expected: CGRect?)] = [
        ("partly scrolled out, not moved", CGRect(x: 10, y: 80, width: 100, height: 40), walked),
        ("same frame", walked, walked),
        ("moved, partly outside its window", CGRect(x: 10, y: 690, width: 100, height: 20), CGRect(x: 10, y: 690, width: 100, height: 10)),
        ("moved out of its window", CGRect(x: 10, y: 900, width: 100, height: 20), nil),
    ]
    for row in table {
        #expect(ClickCheck.visibleFrame(walked: walked, full: row.full, window: window) == row.expected, "\(row.name)")
    }
}
