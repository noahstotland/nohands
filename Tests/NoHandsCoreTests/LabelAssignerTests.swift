import Testing
import CoreGraphics
@testable import NoHandsCore

@Test func labelsOrderedTopToBottomLeftToRight() {
    let a = UIElementInfo(id: 1, frame: CGRect(x: 300, y: 10, width: 50, height: 20), title: "Save", role: "AXButton")
    let b = UIElementInfo(id: 2, frame: CGRect(x: 10, y: 14, width: 50, height: 20), title: "Cancel", role: "AXButton")
    let c = UIElementInfo(id: 3, frame: CGRect(x: 10, y: 200, width: 50, height: 20), title: "Help", role: "AXLink")
    let dup = UIElementInfo(id: 4, frame: a.frame, title: "Save", role: "AXButton")
    let labels = LabelAssigner.assign([a, c, b, dup])
    #expect(labels.count == 3)
    #expect(labels[1] == b); #expect(labels[2] == a); #expect(labels[3] == c)
    #expect(LabelAssigner.assign([a, b, c], limit: 2).count == 2)
}

@Test func findByNamePrefersExact() {
    let els = [UIElementInfo(id: 1, frame: .zero, title: "Save As…", role: "AXButton"),
               UIElementInfo(id: 2, frame: .zero, title: "Save", role: "AXButton"),
               UIElementInfo(id: 3, frame: .zero, title: "Don't Save", role: "AXButton")]
    #expect(LabelAssigner.find(named: "save", in: els)?.id == 2)
    #expect(LabelAssigner.find(named: "save as", in: els)?.id == 1)
    #expect(LabelAssigner.find(named: "don't", in: els)?.id == 3)
    #expect(LabelAssigner.find(named: "quit", in: els) == nil)
    #expect(LabelAssigner.find(named: "  ", in: els) == nil)
}

@Test func spokenNamesRankExactThenNearThenPrefix() {
    let titles = ["Save", "Save As…", "Don't Save", "Downloads", "Send", "Settings", "Café Menu", "Cart", "Card", "Sign Out", "Allow"]
    let els = titles.enumerated().map { UIElementInfo(id: $0.offset + 1, frame: .zero, title: $0.element, role: "AXButton") }
    let table: [(String, String?, NameMatch.Tier?, Bool)] = [
        ("save", "Save", .exact, true), ("save as", "Save As…", .exact, true), ("cafe menu", "Café Menu", .exact, true),
        ("downlods", "Downloads", .near, true), ("setings", "Settings", .near, true),
        ("save button", "Save", .exact, true),          // a trailing role word
        ("don't", "Don't Save", .prefix, true),
        ("carp", nil, .near, false),                    // Cart and Card both: no pick
        ("sand", nil, nil, false),                      // "Send" is never a near miss
        ("alow", nil, nil, false), ("dont safe", nil, nil, false),   // nor "Allow" or "Don't Save"
        ("a", nil, nil, false),                         // too short for prefix or contains
    ]
    for (name, title, tier, unique) in table {
        let m = LabelAssigner.match(named: name, in: els)
        #expect(LabelAssigner.find(named: name, in: els)?.title == title, "\(name)")
        #expect(m?.tier == tier, "\(name)")
        #expect((m?.unique ?? false) == unique, "\(name)")
    }
}

@Test func menuBarItemsNumberAfterThePageKeepingEachGroupsOrder() {
    func el(_ title: String, _ role: String) -> UIElementInfo { UIElementInfo(id: 0, frame: .zero, title: title, role: role) }
    let labels = [1: el("Apple", "AXMenuBarItem"), 2: el("Edit", "AXMenuBarItem"), 3: el("Back", "AXButton"),
                  4: el("Save", "AXMenuItem"), 5: el("Go", "AXLink")]
    let sorted = LabelAssigner.menuBarLast(labels)
    #expect((1...5).map { sorted[$0]?.title } == ["Back", "Save", "Go", "Apple", "Edit"])
    #expect(LabelAssigner.menuBarLast([:]).isEmpty)
}

@Test func orderingPutsMenuBarThenOverlayThenFocusedThenOtherWindowsAndCapsLast() {
    func el(_ title: String, _ role: String, _ surface: ElementSurface, y: Int) -> UIElementInfo {
        UIElementInfo(id: 0, frame: CGRect(x: 0, y: y, width: 10, height: 10), title: title, role: role, surface: surface)
    }
    let elements = [el("Back", "AXButton", .otherWindow, y: 0), el("Save", "AXButton", .focusedWindow, y: 50),
                    el("OK", "AXButton", .overlay, y: 300), el("Edit", "AXMenuBarItem", .focusedWindow, y: -20),
                    el("Name", "AXTextField", .focusedWindow, y: 20)]
    #expect(LabelAssigner.ordered(elements).map(\.title) == ["Edit", "OK", "Name", "Save", "Back"])
    #expect(LabelAssigner.assign(elements, limit: 2).mapValues(\.title) == [1: "Edit", 2: "OK"])
}
