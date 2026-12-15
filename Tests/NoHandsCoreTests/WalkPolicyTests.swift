import Testing
import CoreGraphics
@testable import NoHandsCore

@Test func browserWalkOnlyInBrowsers() {
    let big = WalkPolicy(budget: .seconds(1), maxNodes: 6000, pageFirst: false)
    let table: [(Bool, WalkPolicy, WalkPolicy)] = [
        (true, .app, .browser), (false, .app, .app), (false, big, big), (true, big, WalkPolicy(budget: .seconds(1), maxNodes: 6000, pageFirst: true)),
    ]
    for (isBrowser, d, expected) in table {
        #expect(WalkPolicy.pick(isBrowser: isBrowser, default: d) == expected)
    }
}

@Test func webContentIsExposedForKnownBrowsersAndAnyChromiumOrElectronBundle() {
    let table: [(String?, [String], Bool)] = [
        ("com.google.Chrome", [], true),                                             // the six known browsers, as before
        ("com.tinyspeck.slackmacgap", ["Electron Framework.framework", "Squirrel.framework"], true),
        ("com.spotify.client", ["Chromium Embedded Framework.framework"], true),
        ("com.google.Chrome.beta", ["Google Chrome Framework.framework"], true),
        ("org.chromium.Chromium", ["Chromium Framework.framework"], true),
        ("com.apple.Notes", ["Sparkle.framework", "NotElectron Framework.framework"], false),
        (nil, [], false),
    ]
    for (id, frameworks, expected) in table {
        #expect(WalkPolicy.exposesWebContent(bundleID: id, frameworks: frameworks) == expected, "\(id ?? "-")")
    }
}

@Test func pressOnlyRolesAreActionableOnlyOutsideAListedElement() {
    // role, advertises press, inside a listed element -> probes, actionable
    let table: [(String, Bool, Bool, Bool, Bool)] = [
        ("AXMenuButton", false, false, false, true),
        ("AXButton", false, true, false, true),            // a role on the list needs no probe, even nested
        ("AXGroup", true, false, true, true),
        ("AXImage", false, false, true, false),             // probed, no press
        ("AXStaticText", true, true, false, false),         // a link's inner text shares the link's press
        ("AXWindow", true, false, false, false),
    ]
    for (role, press, inside, probes, actionable) in table {
        #expect(ElementRules.probesPress(role: role, insidePressable: inside) == probes, "\(role)")
        #expect(ElementRules.isActionable(role: role, pressable: press, insidePressable: inside) == actionable, "\(role)")
    }
}

@Test func elementsAreNamedDescribedAndKept() {
    typealias Row = (RawElement, title: String, value: String?, states: [String], readsValue: Bool, kept: Bool)
    let table: [Row] = [
        (RawElement(role: "AXCheckBox", title: "Bold", value: .number(1)), "Bold", nil, ["checked"], true, true),
        (RawElement(role: "AXTextField", placeholder: "Search", value: .text("cats"), focused: true), "Search", "cats", ["focused"], true, true),
        (RawElement(role: "AXTextField", subrole: "AXSecureTextField", value: .text("hunter2")), "password field", nil, ["secure"], false, true),
        (RawElement(role: "AXSecureTextField", value: .text("hunter2"), enabled: false), "password field", nil, ["disabled", "secure"], false, true),
        (RawElement(role: "AXTextArea", value: .text("a long document")), "", nil, [], false, true),
        (RawElement(role: "AXPopUpButton", value: .text("Medium"), expanded: false), "Medium", nil, ["collapsed"], true, true),
        (RawElement(role: "AXSlider", description: "Volume", value: .number(0.5)), "Volume", "0.50", [], true, true),
        (RawElement(role: "AXDisclosureTriangle", value: .number(1)), "", nil, ["expanded"], true, true),
        (RawElement(role: "AXButton", help: "Close the window", selected: true), "Close the window", nil, ["selected"], false, true),
        (RawElement(role: "AXButton"), "", nil, [], false, true),                      // untitled control: kept
        (RawElement(role: "AXCell", value: .text("row data")), "", nil, [], false, false), // untitled cell: dropped
        (RawElement(role: "AXGroup", description: "Card"), "Card", nil, [], false, true),
        (RawElement(role: "AXStaticText", value: .text("Inbox")), "Inbox", nil, [], true, true),   // a clickable text
    ]
    for (raw, title, value, states, reads, kept) in table {
        let d = ElementRules.describe(raw)
        #expect(d.title == title && d.value == value && d.states == states, "\(raw)")
        #expect(ElementRules.readsValue(role: raw.role, subrole: raw.subrole) == reads, "\(raw.role)")
        #expect(ElementRules.keeps(role: raw.role, title: d.title) == kept, "\(raw.role)")
    }
    // role, title -> gets a near: hint (never a row or cell, whose text before it is another row's)
    let near: [(String, String, Bool)] = [("AXButton", "", true), ("AXLink", "Read more", true), ("AXLink", "Pricing", false),
                                          ("AXCell", "", false), ("AXGroup", "", false)]
    for (role, title, wants) in near { #expect(ElementRules.wantsNear(role: role, title: title) == wants, "\(role) \(title)") }
}

@Test func visibilityClipsToContainersAndScreensAndDropsCoveredWindows() {
    let window = CGRect(x: 0, y: 0, width: 400, height: 300)
    let scroll = VisibleArea.narrow(window, by: CGRect(x: 0, y: 100, width: 400, height: 100))
    let screens = [CGRect(x: 0, y: 0, width: 1000, height: 800)]
    // frame, clip -> visible part
    let table: [(CGRect, CGRect?, CGRect?)] = [
        (CGRect(x: 10, y: 150, width: 50, height: 20), scroll, CGRect(x: 10, y: 150, width: 50, height: 20)),
        (CGRect(x: 10, y: 190, width: 50, height: 20), scroll, CGRect(x: 10, y: 190, width: 50, height: 10)),  // half scrolled out
        (CGRect(x: 10, y: 250, width: 50, height: 20), scroll, nil),          // below the scroll area
        (CGRect(x: 10, y: 10, width: 50, height: 20), nil, CGRect(x: 10, y: 10, width: 50, height: 20)),        // no clip (menu bar)
        (CGRect(x: 10, y: 10, width: 0, height: 20), nil, nil),
        (CGRect(x: 10, y: 10, width: 50, height: 20), VisibleArea.narrow(window, by: CGRect(x: 500, y: 0, width: 10, height: 10)), nil),
    ]
    for (frame, clip, expected) in table { #expect(VisibleArea.clip(frame, to: clip) == expected, "\(frame)") }
    #expect(VisibleArea.narrow(window, by: nil) == window && VisibleArea.narrow(nil, by: window) == window)
    #expect(VisibleArea.onScreen(window, screens: screens) && !VisibleArea.onScreen(CGRect(x: 2000, y: 0, width: 5, height: 5), screens: screens))
    #expect(VisibleArea.covered(CGRect(x: 10, y: 10, width: 5, height: 5), by: [window]))
    #expect(!VisibleArea.covered(CGRect(x: 390, y: 10, width: 50, height: 5), by: [window]))   // partly out: stays
    // listed after the focused window, subrole -> may be hidden behind it (a floating panel stays in front)
    let behind: [(Bool, String?, Bool)] = [(true, "AXStandardWindow", true), (false, "AXStandardWindow", false),
                                           (true, "AXFloatingWindow", false), (true, "AXSystemFloatingWindow", false)]
    for (after, subrole, may) in behind { #expect(VisibleArea.mayBeCovered(listedAfterFocused: after, subrole: subrole) == may) }
}

@Test func pressGuardHitTestsTheAppOwningTheWindowUnderThePoint() {
    let own: Int32 = 1, front: Int32 = 2, other: Int32 = 3
    let windows = [WindowEntry(pid: own, bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000)),     // NoHands' badges
                   WindowEntry(pid: other, bounds: CGRect(x: 0, y: 0, width: 50, height: 50), alpha: 0),
                   WindowEntry(pid: other, bounds: CGRect(x: 100, y: 100, width: 50, height: 50)),
                   WindowEntry(pid: front, bounds: CGRect(x: 0, y: 0, width: 500, height: 500))]
    let table: [(CGPoint, Int32)] = [(CGPoint(x: 120, y: 120), other), (CGPoint(x: 10, y: 10), front), (CGPoint(x: 900, y: 900), front)]
    for (point, expected) in table { #expect(HitOwner.pid(at: point, windows: windows, own: own, frontmost: front) == expected, "\(point)") }
}
