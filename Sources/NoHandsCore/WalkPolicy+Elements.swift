import Foundation
import CoreGraphics

/// An attribute value as the walk read it: text, or a number (a checkbox's 1/0, a slider's position).
public enum RawValue: Equatable, Sendable { case text(String), number(Double) }

/// What one element's batched Accessibility read returned, with no CoreFoundation types. Nil means not read or not
/// supported.
public struct RawElement: Equatable, Sendable {
    public var role: String
    public var subrole: String?
    public var title: String?
    public var description: String?
    public var help: String?
    public var placeholder: String?
    public var value: RawValue?
    public var enabled: Bool?
    public var focused: Bool?
    public var selected: Bool?
    public var expanded: Bool?

    public init(role: String, subrole: String? = nil, title: String? = nil, description: String? = nil, help: String? = nil,
                placeholder: String? = nil, value: RawValue? = nil, enabled: Bool? = nil, focused: Bool? = nil,
                selected: Bool? = nil, expanded: Bool? = nil) {
        self.role = role; self.subrole = subrole; self.title = title; self.description = description; self.help = help
        self.placeholder = placeholder; self.value = value; self.enabled = enabled; self.focused = focused
        self.selected = selected; self.expanded = expanded
    }

    public var isSecure: Bool { role == "AXSecureTextField" || subrole == "AXSecureTextField" }
}

/// Which elements the native walk lists, and how each is named and described. The walk (`AXQuery`) only reads;
/// every decision is here.
public enum ElementRules {
    public static let actionableRoles: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton",
        "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXMenuBarItem", "AXTab", "AXSlider", "AXComboBox",
        "AXCell", "AXRow", "AXDisclosureTriangle", "AXIncrementor", "AXDecrementor",
    ]
    /// Roles listed only when they advertise a press (a clickable group, image or text on a web page).
    static let pressRoles: Set<String> = ["AXGroup", "AXImage", "AXStaticText"]
    /// Controls worth listing with no name: the model still sees the role, its state and value.
    static let untitledControlRoles: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXTextField", "AXTextArea",
        "AXComboBox", "AXSlider", "AXLink", "AXTab", "AXDisclosureTriangle", "AXIncrementor", "AXDecrementor",
    ]
    static let checkRoles: Set<String> = ["AXCheckBox", "AXRadioButton"]
    /// Roles whose value says what the control is set to. A text area's value is a document and is never read.
    public static let valueRoles: Set<String> = ["AXTextField", "AXComboBox", "AXSearchField", "AXSlider", "AXPopUpButton", "AXIncrementor"]

    /// Whether the walk spends a call reading this element's actions: a press-only role not inside a listed element
    /// (Chromium gives a link's inner text the link's press, which must not get a number of its own).
    public static func probesPress(role: String, insidePressable: Bool) -> Bool {
        !insidePressable && pressRoles.contains(role)
    }

    public static func isActionable(role: String, pressable: Bool, insidePressable: Bool) -> Bool {
        actionableRoles.contains(role) || (pressable && probesPress(role: role, insidePressable: insidePressable))
    }

    /// Whether the walk reads an element's value: roles whose value is shown, stands in for a name, or says checked
    /// or expanded. Never a password field, and never a text area (a document, which can be megabytes).
    public static func readsValue(role: String, subrole: String?) -> Bool {
        guard !RawElement(role: role, subrole: subrole).isSecure else { return false }
        return valueRoles.contains(role) || subrole == "AXSearchField" || checkRoles.contains(role) || role == "AXStaticText"
            || role == "AXDisclosureTriangle" || TitleSource.allowsValueFallback(role: role, subrole: subrole)
    }

    /// Title, description, the password-field label, placeholder (roles whose value is user data), the value (the
    /// short-label roles `TitleSource` allows), then help text; empty when none.
    public static func name(_ e: RawElement) -> String {
        if let t = nonBlank(e.title) ?? nonBlank(e.description) { return t }
        if e.isSecure { return TitleSource.secureFieldTitle }
        let fallback = TitleSource.allowsValueFallback(role: e.role, subrole: e.subrole)
        if !fallback, let p = nonBlank(e.placeholder) { return p }
        if fallback || e.role == "AXStaticText", case .text(let v)? = e.value, let v = nonBlank(v) { return v }
        return nonBlank(e.help) ?? ""
    }

    /// The agent-desktop state tokens, in its words.
    public static func states(_ e: RawElement) -> [String] {
        var s: [String] = []
        if checkRoles.contains(e.role), case .number(1)? = e.value { s.append("checked") }
        if e.selected == true { s.append("selected") }
        if let open = e.expanded {
            s.append(open ? "expanded" : "collapsed")
        } else if e.role == "AXDisclosureTriangle", case .number(let n)? = e.value {
            s.append(n == 1 ? "expanded" : "collapsed")
        }
        if e.enabled == false { s.append("disabled") }
        if e.focused == true { s.append("focused") }
        // Not shown to the model (`ClaudeRequestBuilder.shownStates`); the conversation loop takes no picture while
        // a password field has focus (NH-206), and the walk keeps only the role, not the secure subrole.
        if e.isSecure { s.append("secure") }
        return s
    }

    /// Whether an agent-desktop node is a password field, by role or subrole in either its words or AX's
    /// (`securetextfield`, `AXSecureTextField`, `password_field`): it gets the `secure` state and no value (NH-217).
    public static func isSecureDesktopNode(role: String, subrole: String?) -> Bool {
        [role, subrole ?? ""].contains { name in
            var n = name.lowercased().filter { !"_- ".contains($0) }
            if n.hasPrefix("ax") { n.removeFirst(2) }
            return n == "securetextfield" || n == "passwordfield"
        }
    }

    /// The value shown after the title: only for `valueRoles`, never for a password field.
    public static func value(_ e: RawElement) -> String? {
        guard !e.isSecure, valueRoles.contains(e.role) || e.subrole == "AXSearchField" else { return nil }
        switch e.value {
        case .text(let t)?: return nonBlank(t)
        case .number(let n)?:
            guard n.isFinite else { return nil }
            return n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(format: "%.2f", n)
        case nil: return nil
        }
    }

    /// Name, value (left out when the name already is the value) and states.
    public static func describe(_ e: RawElement) -> (title: String, value: String?, states: [String]) {
        let title = name(e)
        let v = value(e)
        return (title, v == title ? nil : v, states(e))
    }

    /// Listed: anything named, or an untitled control. An untitled row, cell or press-only element says nothing the
    /// model can use.
    public static func keeps(role: String, title: String) -> Bool {
        nonBlank(title) != nil || untitledControlRoles.contains(role)
    }

    /// Gets a `near:` hint (the nearest text before it): an untitled control, or a link or button with a generic
    /// title ("Read more"). Never a row, cell or group, whose text before it is another row's.
    public static func wantsNear(role: String, title: String) -> Bool {
        nonBlank(title) == nil ? untitledControlRoles.contains(role)
            : (role == "AXLink" || role == "AXButton") && PageText.isGeneric(title)
    }

    /// An untitled press-only group or image is named after the first text inside it (a clickable card's label).
    public static func namedByContent(role: String) -> Bool { role == "AXGroup" || role == "AXImage" }

    static func nonBlank(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

/// Visibility in the walk: a frame counts only for its part inside its window, scroll areas and web area, and on a
/// screen.
public enum VisibleArea {
    /// Finite with area.
    public static func usable(_ r: CGRect) -> Bool {
        r.origin.x.isFinite && r.origin.y.isFinite && r.width.isFinite && r.height.isFinite && r.width > 0 && r.height > 0
    }

    /// The part of `frame` inside `clip` (all of it when there is no clip); nil when nothing of it is.
    public static func clip(_ frame: CGRect, to clip: CGRect?) -> CGRect? {
        guard usable(frame) else { return nil }
        guard let clip else { return frame }
        let i = frame.intersection(clip)
        return usable(i) ? i : nil
    }

    /// The clip after entering a container with `frame`. A container with no usable frame does not clip; one wholly
    /// outside the clip leaves an empty clip (`.zero`), inside which nothing is visible.
    public static func narrow(_ clip: CGRect?, by frame: CGRect?) -> CGRect? {
        guard let frame, usable(frame) else { return clip }
        guard let clip else { return frame }
        let i = clip.intersection(frame)
        return usable(i) ? i : .zero
    }

    public static func onScreen(_ r: CGRect, screens: [CGRect]) -> Bool { screens.contains { $0.intersects(r) } }

    /// Whether a window's elements can be hidden behind the focused window: listed after it (apps list windows front
    /// to back) and not a floating panel, which stays in front of the focused window.
    public static func mayBeCovered(listedAfterFocused: Bool, subrole: String?) -> Bool {
        listedAfterFocused && subrole != "AXFloatingWindow" && subrole != "AXSystemFloatingWindow"
    }

    /// Wholly inside one of `above` (a window in front of it).
    public static func covered(_ r: CGRect, by above: [CGRect]) -> Bool { above.contains { $0.contains(r) } }
}

/// One phase of a walk, for `nohands-cli snapshot --time`.
public struct WalkPhase: Equatable, Sendable {
    public var name: String
    public var ms: Int
    public var nodes: Int
    public init(name: String, ms: Int, nodes: Int) { self.name = name; self.ms = ms; self.nodes = nodes }
}

/// How a walk went: nodes visited, Accessibility calls made, elements found, and whether it finished before its
/// time or node budget ran out.
public struct WalkReport: Equatable, Sendable {
    public var nodes: Int
    public var calls: Int
    public var found: Int
    public var complete: Bool
    public var phases: [WalkPhase]
    public init(nodes: Int = 0, calls: Int = 0, found: Int = 0, complete: Bool = true, phases: [WalkPhase] = []) {
        self.nodes = nodes; self.calls = calls; self.found = found; self.complete = complete; self.phases = phases
    }
}

/// An on-screen window as the window server lists it, front to back.
public struct WindowEntry: Equatable, Sendable {
    public var pid: Int32
    public var bounds: CGRect
    public var alpha: Double
    public init(pid: Int32, bounds: CGRect, alpha: Double = 1) { self.pid = pid; self.bounds = bounds; self.alpha = alpha }
}

public enum HitOwner {
    /// The app whose window is frontmost under `point`, skipping NoHands' own (`own`, the badges and HUD) and
    /// invisible windows; `frontmost` when none is there.
    public static func pid(at point: CGPoint, windows: [WindowEntry], own: Int32, frontmost: Int32) -> Int32 {
        windows.first { $0.pid != own && $0.alpha > 0 && $0.bounds.contains(point) }?.pid ?? frontmost
    }
}
