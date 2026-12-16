import Foundation
import CoreGraphics

/// The app in front and its focused element, as read just before typing. `element` is an opaque token (equal for the
/// same element); nil fields are unknown.
public struct FocusSnapshot: Equatable, Sendable {
    public var pid: Int32?
    public var app: String?
    public var element: Int?
    public init(pid: Int32? = nil, app: String? = nil, element: Int? = nil) {
        self.pid = pid
        self.app = app
        self.element = element
    }
}

public enum FocusCheck {
    public static let focusMoved = "the focus moved"

    /// Why typing must stop, or nil to go on: another app came to the front, or (with `checkElement`, between pieces of
    /// one text) the focus moved to another element. Anything unknown goes on: a failed read alone never blocks typing.
    public static func failure(aimed: FocusSnapshot, now: FocusSnapshot, checkElement: Bool) -> String? {
        if let a = aimed.pid, let n = now.pid, a != n { return "\(now.app ?? "another app") is in front now" }
        if checkElement, let a = aimed.element, let n = now.element, a != n { return focusMoved }
        return nil
    }
}

/// An element re-read at the moment of a click: its frame now (nil when it is gone), what a hit test at its click
/// point found, and whether it has a press action.
public struct ElementRecheck: Equatable, Sendable {
    public enum Hit: Equatable, Sendable {
        /// The element itself or one inside it.
        case target
        /// A container of the element: the tree is coarser there, and nothing from another branch is on top.
        case ancestor
        /// Something else of the same app: the element is covered.
        case other
        /// Another app's window: the element is covered by it.
        case otherApp
        /// No answer, or NoHands's own overlay.
        case unknown
    }
    public var live: CGRect?
    public var hit: Hit
    public var pressable: Bool
    /// Its title read now (title, else description); nil when it has none or cannot be read.
    public var title: String?
    /// Whether its app is the one in front.
    public var inFrontApp: Bool
    public init(live: CGRect?, hit: Hit, pressable: Bool, title: String? = nil, inFrontApp: Bool = true) {
        self.live = live
        self.hit = hit
        self.pressable = pressable
        self.title = title
        self.inFrontApp = inFrontApp
    }
}

public enum ClickChoice: Equatable, Sendable {
    case click(CGPoint)
    /// The element's own press action.
    case press
    case fail(String)
}

public enum ClickCheck {
    public static let gone = "element changed, look again"
    public static let covered = "element covered, look again"

    /// Clicks where the element is now when nothing else is on top of it there. A covered (or off-screen) element is
    /// pressed with its own action only for a plain left click, in the app in front, under a cover from that same app,
    /// and with the title the step chose it by (`title`, so the press guard judged what is pressed); otherwise the step
    /// fails so the screen is read again. With `pressFirst` (NH-387) an element that may be pressed is pressed even in
    /// plain view, so the pointer stays where the user left it.
    public static func choose(_ r: ElementRecheck, title: String, button: MouseButton, count: Int, screens: [CGRect],
                              pressFirst: Bool = false) -> ClickChoice {
        guard let live = r.live else { return .fail(gone) }
        let mayPress = r.pressable && button == .left && count == 1 && r.inFrontApp && r.hit != .otherApp && r.title == title
        if pressFirst, mayPress { return .press }
        let onScreen = screens.isEmpty || screens.contains { $0.intersects(live) }
        if onScreen, r.hit != .other, r.hit != .otherApp {
            return .click(UIElementInfo(id: 0, frame: live, title: "", role: "").clickPoint(screens: screens))
        }
        return mayPress ? .press : .fail(covered)
    }
}

extension ClickCheck {
    /// The walk keeps only the part of a frame that shows (clipped to its window, scroll areas and web area): a full
    /// frame that holds the walked one is the same element, not moved.
    public static func isUnmoved(walked: CGRect, full: CGRect) -> Bool {
        full.insetBy(dx: -1, dy: -1).contains(walked)
    }

    /// Where to aim on an element re-read now: the walked (visible) part while it has not moved, else its new frame
    /// clipped to its window; nil when nothing of it shows there.
    public static func visibleFrame(walked: CGRect, full: CGRect, window: CGRect?) -> CGRect? {
        isUnmoved(walked: walked, full: full) ? walked : VisibleArea.clip(full, to: window)
    }

    /// Whether a recheck may take an element whose frame changed as the same one, matched by role and title: only
    /// when no other element the step saw has that role and title (a list of "Reply" buttons needs the exact frame).
    public static func mayFollowMove(_ element: UIElementInfo, among seen: [UIElementInfo]) -> Bool {
        guard !element.title.isEmpty else { return false }
        return seen.filter { $0.role == element.role && $0.title == element.title }.count <= 1
    }
}

public enum ScrollAim {
    /// The focused window's centre when the pointer is outside it (the scroll goes there); nil to scroll where it is.
    public static func point(pointer: CGPoint?, window: CGRect?) -> CGPoint? {
        guard let window, !window.isEmpty else { return nil }
        if let pointer, window.contains(pointer) { return nil }
        return CGPoint(x: window.midX, y: window.midY)
    }
}

public enum PointerGlide {
    /// Points every `stepMs` from `from` to `to`, easing out, ending exactly on `to`. Just `to` when there is nothing to
    /// show: no duration, an unknown start, or under a point to travel.
    public static func path(from: CGPoint?, to: CGPoint, durationMs: Int, stepMs: Int = 8) -> [CGPoint] {
        guard let from, durationMs > 0, stepMs > 0, hypot(to.x - from.x, to.y - from.y) >= 1 else { return [to] }
        let steps = max(1, durationMs / stepMs)
        return (1...steps).map { i in
            let t = Double(i) / Double(steps)
            let e = CGFloat(1 - pow(1 - t, 3))
            return i == steps ? to : CGPoint(x: from.x + (to.x - from.x) * e, y: from.y + (to.y - from.y) * e)
        }
    }
}
