import Testing
import Foundation
import CoreGraphics
@testable import NoHandsCore

func fixture(_ name: String) -> [String: Any] {
    let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")!
    let root = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    return root["data"] as! [String: Any]
}

@Test func parsesWindowSnapshotDepthFirstWithRefsValuesAndStates() {
    let s = DesktopSnapshot.parse(fixture("agent-desktop-window"))!
    #expect(s.app == "Claude" && s.snapshotID == "sydxanrtq4m1a" && s.windowID == "w-100" && s.windowTitle == "Claude" && s.complete)
    #expect(s.elements.count == 5 && s.elements.map(\.id) == [1, 2, 3, 4, 5])
    let listed = s.elements.filter(DesktopSnapshot.listable)
    #expect(listed.map(\.title) == ["Hide sidebar", "New chat", "", "Remember me"])   // textfield listed by role, unnamed group dropped
    #expect(listed[2].role == "textfield" && listed[2].value == "cats")
    #expect(listed[3].states == ["checked"] && listed[3].value == "1" && listed[0].ref == "@sydxanrtq4m1a:e2")
    #expect(listed[0].frame == CGRect(x: 84, y: 40, width: 28, height: 28))
}

@Test func elementsWithoutBoundsGetZeroFrame() {
    let s = DesktopSnapshot.parse(fixture("agent-desktop-finder-menubar"))!
    #expect(!s.complete && s.elements.count == 294)
    #expect(s.elements.allSatisfy { $0.frame == .zero } && s.elements[1].title == "About This Mac")
    #expect(s.windowID == "w-11305")
}

@Test func parseRejectsEnvelopesWithoutATree() {
    #expect(DesktopSnapshot.parse(["app": "X"]) == nil)
}

@Test func findMatchParses() {
    let data: [String: Any] = ["match": ["ref_id": "@s1:e1", "role": "menuitem", "name": "New Folder", "path": ["menu", "menuitem:File"], "states": ["disabled"]], "snapshot_id": "s1"]
    let m = DesktopFindMatch.parse(data)!
    #expect(m.ref == "@s1:e1" && m.disabled && m.path == ["menu", "menuitem:File"] && m.name == "New Folder" && m.role == "menuitem")
    #expect(DesktopFindMatch.parse(["match": NSNull(), "snapshot_id": "s1"]) == nil)
}

@Test func uiElementInfoKeepsItsOldInitializer() {
    let e = UIElementInfo(id: 1, frame: .zero, title: "t", role: "AXButton")
    #expect(e.ref == nil && e.value == nil && e.states.isEmpty)
}

@Test func closedSurfaceIsOneWhoseListedItemsAreAllOffscreen() {
    func el(_ title: String, _ states: [String]) -> UIElementInfo {
        UIElementInfo(id: 1, frame: .zero, title: title, role: "menuitem", ref: "@s:e1", value: nil, states: states)
    }
    func snap(_ e: [UIElementInfo]) -> DesktopSnapshot {
        DesktopSnapshot(app: "Chrome", snapshotID: "s", windowID: nil, windowTitle: nil, complete: true, elements: e)
    }
    let apple = [el("About This Mac", ["offscreen"]), el("System Settings…", ["offscreen"]), el("", ["offscreen"])]
    #expect(snap(apple).isClosedSurface)                                                   // the phantom Apple menu
    #expect(!snap(apple + [el("Copy", [])]).isClosedSurface)                               // a real menu is on screen
    #expect(snap(apple + [el("", [])]).isClosedSurface)                                    // unlisted nodes don't count
    #expect(!snap([]).isClosedSurface)                                                     // nothing to judge
}

@Test func aPasswordFieldIsMarkedSecureAndKeepsNoValue() {
    func node(_ role: String, subrole: String? = nil) -> [String: Any] {
        var n: [String: Any] = ["ref_id": "@s:e1", "role": role, "value": "hunter2", "states": ["focused"]]
        n["subrole"] = subrole
        return n
    }
    // (node, marked secure)
    let table: [([String: Any], Bool)] = [
        (node("securetextfield"), true), (node("secure_text_field"), true), (node("AXSecureTextField"), true),
        (node("textfield", subrole: "AXSecureTextField"), true), (node("password_field"), true), (node("textfield"), false),
    ]
    for (n, secure) in table {
        let e = DesktopSnapshot.parse(["tree": n])!.elements[0]
        #expect(e.states == (secure ? ["focused", "secure"] : ["focused"]) && (e.value == nil) == secure, "\(n)")
        #expect(DesktopSnapshot.listable(e), "\(n)")   // listed with no name, so a focused one withholds the picture
    }
}

@Test func aNodeKeepsItsSubroleAndWhetherItSitsInATab() {
    let close: [String: Any] = ["ref_id": "@s:e2", "role": "button", "subrole": "AXCloseButton"]
    let none: [String: Any] = ["ref_id": "@s:e3", "role": "button", "subrole": NSNull()]
    let tab: [String: Any] = ["ref_id": "@s:e1", "role": "tab", "name": "Inbox", "children": [close]]
    let tree: [String: Any] = ["role": "window", "children": [tab, none, ["ref_id": "@s:e4", "role": "button"]]]
    let elements = DesktopSnapshot.parse(["tree": tree])!.elements
    // (ref, subrole: nil, unknown, when the node reports none or null, in a tab)
    let table: [(String, String?, Bool)] = [("@s:e1", nil, false), ("@s:e2", "AXCloseButton", true), ("@s:e3", nil, false), ("@s:e4", nil, false)]
    #expect(elements.map { [$0.ref ?? "", $0.subrole ?? "-", "\($0.inTab)"] } == table.map { [$0.0, $0.1 ?? "-", "\($0.2)"] })
}
