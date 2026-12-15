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
        ([.pressMouse(.left), .moveCursor(.relative(dx: 10, dy: 0)), .releaseMouse(.left)], .none, p, [p, CGPoint(x: 15, y: 5)]),
        ([.drag(from: .label(1), to: .point(p))], .none, nil, [p]),
        ([.click(.numbered(5), button: .left, count: 1)], .grid(grid), nil, [CGPoint(x: 150, y: 150)]),
    ]
    for (actions, overlay, cursor, expected) in table {
        #expect(IrreversibleGuard.pressPoints(actions, labels: [1: send], overlay: overlay, cursor: cursor) == expected, "\(actions)")
    }
}
