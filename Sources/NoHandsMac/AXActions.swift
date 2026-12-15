import AppKit
import ApplicationServices
import NoHandsCore

/// Reads made at the moment of acting: the focus before typing, and the element behind a click.
extension AXQuery {
    /// How many parents a hit test result or the element is walked up to relate the two.
    static let hitDepth = 12

    /// The frontmost app's pid and name, and a token for its focused element (equal for the same element).
    public func focusSnapshot() -> FocusSnapshot {
        guard let app = NSWorkspace.shared.frontmostApplication else { return FocusSnapshot() }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 0.1)
        let focused = Self.element(appEl, kAXFocusedUIElementAttribute).map { Int(bitPattern: CFHash($0)) }
        return FocusSnapshot(pid: app.processIdentifier, app: app.localizedName, element: focused)
    }

    /// The element this instance's last walk returned, re-read now: its frame (nil when gone), what is on top at its
    /// click point, and whether it has a press action. Nil when it cannot be told apart from a different element: an
    /// agent-desktop element, an id this instance never handed out, or one a later walk gave to something else.
    public func recheck(_ info: UIElementInfo, screens: [CGRect], allowMoved: Bool) -> ElementRecheck? {
        guard let el = verified(info, allowMoved: allowMoved) else { return nil }
        guard let live = Self.frame(el), live.width > 0, live.height > 0 else {
            return ElementRecheck(live: nil, hit: .unknown, pressable: false)
        }
        var shown = info
        shown.frame = live
        let point = shown.clickPoint(screens: screens)
        var pid: pid_t = 0
        let front = AXUIElementGetPid(el, &pid) == .success && pid == NSWorkspace.shared.frontmostApplication?.processIdentifier
        return ElementRecheck(live: live, hit: hit(at: point, target: el), pressable: Self.hasPress(el),
                              title: Self.string(el, kAXTitleAttribute) ?? Self.string(el, kAXDescriptionAttribute),
                              inFrontApp: front)
    }

    /// Presses the element with its own action; false when it has none, it is gone, or the app refused.
    public func pressElement(_ info: UIElementInfo, allowMoved: Bool) -> Bool {
        guard let el = verified(info, allowMoved: allowMoved), Self.hasPress(el) else { return false }
        AXUIElementSetMessagingTimeout(el, 0.5)
        return AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
    }

    /// The handle behind `info.id`, only when its role still matches and its frame too, or (with `allowMoved`) its title.
    private func verified(_ info: UIElementInfo, allowMoved: Bool) -> AXUIElement? {
        guard info.ref == nil, let el = element(for: info.id) else { return nil }
        AXUIElementSetMessagingTimeout(el, 0.1)
        guard Self.string(el, kAXRoleAttribute) == info.role else { return nil }
        if Self.frame(el) == info.frame { return el }
        guard allowMoved else { return nil }
        let title = Self.string(el, kAXTitleAttribute) ?? Self.string(el, kAXDescriptionAttribute)
        return title != nil && title == info.title ? el : nil
    }

    private func hit(at point: CGPoint, target: AXUIElement) -> ElementRecheck.Hit {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.1)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success,
              let hit = found else { return .unknown }
        var pid: pid_t = 0
        // The overlay (number badges, the click ring) is NoHands's own window: it says nothing about the app below.
        if AXUIElementGetPid(hit, &pid) == .success, pid == ProcessInfo.processInfo.processIdentifier { return .unknown }
        if Self.chain(from: hit).contains(where: { CFEqual($0, target) }) { return .target }
        if Self.chain(from: target).contains(where: { CFEqual($0, hit) }) { return .ancestor }
        var targetPid: pid_t = 0
        if AXUIElementGetPid(target, &targetPid) == .success, targetPid != pid { return .otherApp }
        return .other
    }

    /// The element and its parents, up to `hitDepth`.
    private static func chain(from el: AXUIElement) -> [AXUIElement] {
        var out = [el]
        var current = el
        while out.count <= hitDepth, let parent = element(current, kAXParentAttribute) {
            out.append(parent)
            current = parent
        }
        return out
    }

    private static func hasPress(_ el: AXUIElement) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyActionNames(el, &names) == .success, let list = names as? [String] else { return false }
        return list.contains(kAXPressAction)
    }
}
