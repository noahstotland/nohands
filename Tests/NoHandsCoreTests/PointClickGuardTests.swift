import Testing
import CoreGraphics
@testable import NoHandsCore

@Test func pointClicksOnWindowAndTabButtonsNeedTheRequest() {
    func button(_ title: String? = nil, _ subrole: String? = nil, inTab: Bool = false) -> [PointHit] {
        [.element(HitElement(role: "AXButton", subrole: subrole, title: title, inTab: inTab))]
    }
    let close = button(nil, "AXCloseButton"), minimize = button(nil, "AXMinimizeButton"), zoom = button(nil, "AXZoomButton")
    let tabClose = button("Close", inTab: true), send = button("Send")
    let (closeWhy, minWhy, zoomWhy, tabWhy) = (PointClickGuard.Kind.windowClose.reason, PointClickGuard.Kind.minimize.reason,
                                               PointClickGuard.Kind.zoom.reason, PointClickGuard.Kind.tabClose.reason)
    // (what the hit test found, goal, confirmed, pointLike, verdict)
    let table: [([PointHit], String, Set<String>, Bool, PointClickGuard.Verdict)] = [
        (close, "reply to Anna", [], true, .refuse(closeWhy)), (close, "close this window", [], true, .run),
        (close, "don't close anything, open mail", [], true, .refuse(closeWhy)),
        (minimize, "reply to Anna", [], true, .refuse(minWhy)), (minimize, "minimize Safari", [], true, .run),
        (zoom, "reply to Anna", [], true, .refuse(zoomWhy)), (zoom, "make it full screen", [], true, .run),
        (button(nil, "AXFullScreenButton"), "maximize the window", [], true, .run),
        (tabClose, "reply to Anna", [], true, .refuse(tabWhy)), (tabClose, "close the ad tab", [], true, .run),
        (button("Close Tab"), "reply to Anna", [], true, .refuse(tabWhy)),
        (button(nil, "AXCloseButton", inTab: true), "reply to Anna", [], true, .refuse(tabWhy)),
        // a banner's own Close stays clickable: the tab rules tell the model to dismiss an overlay with it
        (button("Close"), "reply to Anna", [], true, .run),
        (send, "reply to Anna", [], true, .ask("send")), (send, "send the reply", [], true, .run),
        (send, "reply to Anna", ["send"], true, .run),
        // nothing readable at a point: refused, or asked about when the request allows closing
        ([.unreadable], "reply to Anna", [], true, .refuse(PointClickGuard.unreadableReason)),
        ([.unreadable], "close the popup", [], true, .ask(PointClickGuard.unknownClick)),
        ([.unreadable], "close the popup", [PointClickGuard.unknownClick], true, .run),
        ([.unreadable], "reply to Anna", [], false, .run),   // a label or named click knows its element
        // both apps under the point are judged: a harmless overlay does not hide a close box below it
        ([.element(HitElement(role: "AXGroup"))] + close, "reply to Anna", [], true, .refuse(closeWhy)),
        ([.unreadable] + send, "reply to Anna", [], true, .ask("send")),
    ]
    for (hits, goal, confirmed, pointLike, expected) in table {
        #expect(PointClickGuard.verdict([hits], goal: goal, confirmed: confirmed, pointLike: pointLike) == expected, "\(hits) / \(goal)")
    }
    // several points: a refusal wins; asks are joined without repeats
    #expect(PointClickGuard.verdict([send, close], goal: "reply", pointLike: true) == .refuse(closeWhy))
    #expect(PointClickGuard.verdict([send, button("Delete"), send], goal: "reply", pointLike: true) == .ask("send and delete"))
}

@Test func theHitElementIsTheButtonAroundTheIconNotTheIcon() {
    let icon = HitNode(role: "AXImage", description: "x")
    let closeBox = HitNode(role: "AXButton", subrole: "AXCloseButton", description: "close tab")
    let tab = HitNode(role: "AXRadioButton", subrole: "AXTabButton", title: "Inbox")
    let window = HitNode(role: "AXWindow", title: "Mail")
    // (chain from the hit element up, the element the press lands on)
    let table: [([HitNode], HitElement)] = [
        ([icon, closeBox, tab, window], HitElement(role: "AXButton", subrole: "AXCloseButton", title: "close tab", inTab: true)),
        ([HitNode(role: "AXStaticText", value: "Send"), HitNode(role: "AXButton", title: "Send"), window],
         HitElement(role: "AXButton", title: "Send")),
        ([HitNode(role: "AXStaticText", value: "Hello"), HitNode(role: "AXGroup"), window], HitElement(role: "AXStaticText", title: "Hello")),
        ([window, HitNode(role: "AXButton", title: "Behind")], HitElement(role: "AXWindow", title: nil)),
        ([], HitElement(role: "")),
    ]
    for (chain, expected) in table { #expect(PointClickGuard.element(from: chain) == expected, "\(chain)") }
}

@Test func pressPointsFollowTheStepsPointer() {
    let send = UIElementInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 40), title: "Send", role: "AXButton")
    let grid = GridModel(bounds: CGRect(x: 0, y: 0, width: 300, height: 300), columns: 3, rows: 3)
    let p = CGPoint(x: 5, y: 5)
    // (actions, overlay, real pointer, points pressed)
    let table: [([Action], OverlayState, CGPoint?, [CGPoint])] = [
        ([.click(.point(p), button: .left, count: 1)], .none, nil, [p]),
        ([.click(.label(1), button: .left, count: 1)], .none, p, []),   // a label: its element is known
        ([.moveCursor(.label(1)), .click(.cursor, button: .left, count: 1)], .none, nil, [CGPoint(x: 50, y: 20)]),
        ([.click(.cursor, button: .left, count: 1)], .none, nil, []),    // pointer unknown: left to the press-time check
        // a move with the button held is a press point too: the release, or any `releaseAll`, lands there
        ([.pressMouse(.left), .moveCursor(.relative(dx: 10, dy: 0)), .releaseMouse(.left)], .none, p,
         [p, CGPoint(x: 15, y: 5), CGPoint(x: 15, y: 5)]),
        ([.moveCursor(.relative(dx: 10, dy: 0))], .none, p, []),
        ([.drag(from: .label(1), to: .point(p))], .none, nil, [p]),
        ([.click(.numbered(5), button: .left, count: 1)], .grid(grid), nil, [CGPoint(x: 150, y: 150)]),
    ]
    for (actions, overlay, cursor, expected) in table {
        #expect(IrreversibleGuard.pressPoints(actions, labels: [1: send], overlay: overlay, cursor: cursor) == expected, "\(actions)")
    }
}

@Test func everyRouteToAWindowButtonGetsTheSameVerdict() {
    let frame = CGRect(x: 0, y: 0, width: 20, height: 20)
    func judge(_ actions: [Action], _ e: UIElementInfo, live: [PointHit] = [.unreadable], goal: String) -> PointClickGuard.Verdict {
        let targets = IrreversibleGuard.pressTargets(actions, labels: [1: e], cursor: nil)
        return PointClickGuard.verdict(targets.map { PointClickGuard.hits(known: $0.element, at: $0.point) { _ in live } },
                                       goal: goal, pointLike: true)
    }
    let label: [Action] = [.click(.label(1), button: .left, count: 1)], fallback: [Action] = [.setChecked(.label(1), true)]
    // (subrole, AX's name for it, in a tab, a request that allows it, the refusal)
    let kinds: [(String, String, Bool, String, PointClickGuard.Kind)] = [
        ("AXCloseButton", "close button", false, "close this window", .windowClose),
        ("AXMinimizeButton", "minimize button", false, "minimize Safari", .minimize),
        ("AXZoomButton", "zoom button", false, "zoom the window", .zoom),
        ("AXCloseButton", "close button", true, "close the ad tab", .tabClose),
    ]
    for (subrole, name, inTab, allowing, kind) in kinds {
        let native = UIElementInfo(id: 1, frame: frame, title: "", role: "AXButton", subrole: subrole, inTab: inTab)
        let desktop = UIElementInfo(id: 1, frame: frame, title: "", role: "button", ref: "@s:e1", inTab: inTab)   // no subrole reported
        let named = UIElementInfo(id: 1, frame: .zero, title: name, role: "button", ref: "@s:e1", inTab: inTab)
        let live: [PointHit] = [.element(HitElement(role: "AXButton", subrole: subrole, inTab: inTab))]
        // (route, verdict for "reply to Anna", verdict for the allowing request)
        let routes: [(String, (String) -> PointClickGuard.Verdict)] = [
            ("point", { PointClickGuard.verdict([live], goal: $0, pointLike: true) }),
            ("native label", { judge(label, native, goal: $0) }),
            ("native click fallback", { judge(fallback, native, goal: $0) }),
            ("agent-desktop label, read at its centre", { judge(label, desktop, live: live, goal: $0) }),
            ("by name, agent-desktop", { judge([.click(.element(named: name), button: .left, count: 1)], named, goal: $0) }),
            ("click fallback by name", { judge([.focusElement(.named(name))], named, goal: $0) }),
        ]
        for (route, verdict) in routes {
            #expect(verdict("reply to Anna") == .refuse(kind.reason), "\(route) / \(subrole) / tab \(inTab)")
            #expect(verdict(allowing) == .run, "\(route) / \(subrole) / tab \(inTab) / \(allowing)")
        }
    }
    let unknown = UIElementInfo(id: 1, frame: frame, title: "", role: "button", ref: "@s:e1")
    let offscreen = UIElementInfo(id: 1, frame: frame, title: "Load more", role: "button", ref: "@s:e1", states: ["offscreen"])
    let box = UIElementInfo(id: 1, frame: .zero, title: "Remember me", role: "checkbox", ref: "@s:e1")
    let composer = UIElementInfo(id: 1, frame: frame, title: "Send a message", role: "AXTextField", subrole: "")
    let send = UIElementInfo(id: 1, frame: frame, title: "Send", role: "AXButton", subrole: "")
    // (actions, element, what is at its centre, goal, verdict)
    let rest: [([Action], UIElementInfo, [PointHit], String, PointClickGuard.Verdict)] = [
        // a button whose subrole nobody could read, with nothing readable where it is: the unreadable-point rule
        (label, unknown, [.unreadable], "reply to Anna", .refuse(PointClickGuard.unreadableReason)),
        (label, unknown, [.unreadable], "close the popup", .ask(PointClickGuard.unknownClick)),
        (label, unknown, [.element(HitElement(role: "AXButton"))], "reply to Anna", .run),
        // no live hit test can read it (off screen, or no frame): judged by its name, as AX names a window's buttons
        (label, offscreen, [.unreadable], "reply to Anna", .run),
        (label, UIElementInfo(id: 1, frame: .zero, title: "Load more", role: "button", ref: "@s:e1"), [.unreadable], "reply to Anna", .run),
        (label, UIElementInfo(id: 1, frame: .zero, title: "close button", role: "button", ref: "@s:e1"), [.unreadable], "reply to Anna",
         .refuse(PointClickGuard.Kind.windowClose.reason)),
        // a close box off screen whose tab nobody reported (a tab as a radio button) counts as a tab's close box
        (label, UIElementInfo(id: 1, frame: frame, title: "×", role: "button", ref: "@s:e1", states: ["offscreen"]), [.unreadable],
         "reply to Anna", .refuse(PointClickGuard.Kind.tabClose.reason)),
        (fallback, box, [.unreadable], "reply to Anna", .run),   // only a button can be a window's button
        ([.typeInto(.label(1), "hi")], composer, [.unreadable], "reply to Anna", .run),   // a field's title presses nothing
        (label, send, [.unreadable], "reply to Anna", .ask("send")),
    ]
    for (actions, e, live, goal, expected) in rest { #expect(judge(actions, e, live: live, goal: goal) == expected, "\(e.title) / \(goal)") }
    // a click fallback into a field lands on the text inside it, named like the field: it presses nothing
    let draft = PointClickGuard.element(from: [HitNode(role: "AXStaticText", value: "Send a message"), HitNode(role: "AXTextArea")])
    #expect(PointClickGuard.verdict([PointClickGuard.hits(known: composer, at: .zero) { _ in [.element(draft)] }],
                                    goal: "reply to Anna", pointLike: false) == .run)
}

@Test func pressTargetsFindEveryPress() {
    func e(_ n: Int, _ title: String, x: CGFloat) -> UIElementInfo {
        UIElementInfo(id: n, frame: CGRect(x: x, y: 0, width: 10, height: 10), title: title, role: "AXButton", subrole: "")
    }
    let labels = [1: e(1, "Save", x: 0), 2: e(2, "Save draft", x: 20)]
    let held: [Action] = [.pressMouse(.left), .moveCursor(.label(2))]
    // (actions, overlay, what each press lands on: a point "x,y" or an element's title)
    let table: [([Action], OverlayState, [String])] = [
        ([.drag(from: .point(.zero), to: .label(2))], .none, ["Save draft"]),
        ([.drag(from: .point(.zero), to: .element(named: "Save draft"))], .none, ["Save draft"]),
        ([.click(.numbered(7), button: .left, count: 1)], .labels([7: labels[2]!]), ["Save draft"]),   // a badge number
        ([.focusElement(.named("Save"))], .none, ["Save", "Save", "Save draft"]),   // and what agent-desktop's contains may pick
        (held, .none, ["5,5", "Save draft"]), ([.moveCursor(.label(2))], .none, []),
    ]
    for (actions, overlay, expected) in table {
        let found = IrreversibleGuard.pressTargets(actions, labels: labels, overlay: overlay, cursor: CGPoint(x: 5, y: 5))
        #expect(found.map { $0.element?.title ?? $0.point.map { "\(Int($0.x)),\(Int($0.y))" } ?? "" } == expected, "\(actions)")
    }
}

@Test func windowActionsNeedTheWordsTheirButtonsNeed() {
    func window(_ op: DesktopWindowOp) -> [Action] { [.windowAction(op, app: "Safari", title: nil)] }
    // (action, goal, allowed)
    let table: [(DesktopWindowOp, String, Bool)] = [
        (.minimize, "reply to Anna", false), (.minimize, "minimize Safari", true), (.minimize, "hide this window", true),
        (.minimize, "don't minimize anything, open mail", false),
        (.maximize, "reply to Anna", false), (.maximize, "maximize the window", true), (.maximize, "make it full screen", true),
        (.maximize, "zoom the window", true),
        (.restore, "reply to Anna", true), (.focus, "reply to Anna", true),
    ]
    for (op, goal, allowed) in table {
        let why = PointClickGuard.windowActionBlocked(window(op), goal: goal)
        #expect(why == (allowed ? nil : "blocked: window \(op.rawValue) not allowed for this request"), "\(op) / \(goal)")
    }
}
