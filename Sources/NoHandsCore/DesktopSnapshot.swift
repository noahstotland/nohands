import Foundation
import CoreGraphics

/// An agent-desktop `snapshot` flattened into numbered elements (depth-first, as agent-desktop drills).
public struct DesktopSnapshot: Equatable, Sendable {
    public var app: String
    public var snapshotID: String
    public var windowID: String?
    public var windowTitle: String?
    public var complete: Bool
    /// Every node with a `ref_id`, ids 1…N in depth-first order; `frame` is zero when the node had no bounds.
    public var elements: [UIElementInfo]

    public init(app: String, snapshotID: String, windowID: String?, windowTitle: String?, complete: Bool, elements: [UIElementInfo]) {
        self.app = app; self.snapshotID = snapshotID; self.windowID = windowID; self.windowTitle = windowTitle
        self.complete = complete; self.elements = elements
    }

    public static let editableRoles: Set<String> = ["textfield", "textarea", "searchfield", "combobox"]

    /// Worth showing the model: it has a ref and a name, or a value, or is a field the user could type into.
    public static func listable(_ e: UIElementInfo) -> Bool {
        guard e.ref != nil else { return false }
        if !e.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if let v = e.value, !v.isEmpty { return true }
        // A password field is listed even with no name: the screenshot rule must see it focused.
        return editableRoles.contains(e.role) || e.states.contains("secure")
    }

    /// A surface snapshot of a menu that is not open: agent-desktop lists the closed Apple menu as a `menu` surface in
    /// every app, with each item `offscreen`. An open menu, sheet, alert or popover is drawn on screen.
    public var isClosedSurface: Bool {
        let listed = elements.filter(Self.listable)
        return !listed.isEmpty && listed.allSatisfy { $0.states.contains("offscreen") }
    }

    /// `data` of a snapshot envelope; nil without a `tree`.
    public static func parse(_ data: [String: Any]) -> DesktopSnapshot? {
        guard let tree = data["tree"] as? [String: Any] else { return nil }
        var elements: [UIElementInfo] = []
        func walk(_ node: [String: Any], inTab: Bool) {
            let role = node["role"] as? String ?? ""
            let subrole = Self.subrole(node)
            if let ref = node["ref_id"] as? String {
                // A password field: marked so no picture is taken while it has focus, and its value is never kept.
                let secure = ElementRules.isSecureDesktopNode(role: role, subrole: subrole)
                elements.append(UIElementInfo(
                    id: elements.count + 1, frame: frame(node["bounds"]),
                    title: node["name"] as? String ?? "", role: role,
                    ref: ref, value: secure ? nil : value(node["value"]),
                    states: (node["states"] as? [String] ?? []) + (secure ? ["secure"] : []),
                    subrole: subrole, inTab: inTab))
            }
            let tab = inTab || [role, subrole ?? ""].contains { ["tab", "tabbutton"].contains(PointClickGuard.plain($0)) }
            for child in node["children"] as? [[String: Any]] ?? [] { walk(child, inTab: tab) }
        }
        walk(tree, inTab: false)
        let window = data["window"] as? [String: Any]
        return DesktopSnapshot(app: data["app"] as? String ?? "", snapshotID: data["snapshot_id"] as? String ?? "",
                               windowID: window?["id"] as? String, windowTitle: window?["title"] as? String,
                               complete: data["complete"] as? Bool ?? true, elements: elements)
    }

    /// A node's subrole: its text, `""` for null (it has none), nil when the node does not report one (unknown, NH-222).
    static func subrole(_ node: [String: Any]) -> String? {
        switch node["subrole"] {
        case let s as String: return s
        case is NSNull: return ""
        default: return nil
        }
    }

    private static func frame(_ v: Any?) -> CGRect {
        guard let b = v as? [String: Any], let x = b["x"] as? Double, let y = b["y"] as? Double,
              let w = b["width"] as? Double, let h = b["height"] as? Double else { return .zero }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Strings as they are; numbers and booleans as text; anything else (null, objects) nil.
    public static func value(_ v: Any?) -> String? {
        switch v {
        case let s as String: return s
        case let n as NSNumber: return CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue
        default: return nil
        }
    }
}

/// `data.match` of a `find --first` envelope.
public struct DesktopFindMatch: Equatable, Sendable {
    public var ref: String
    public var role: String
    public var name: String
    public var path: [String]
    public var disabled: Bool

    public init(ref: String, role: String, name: String, path: [String], disabled: Bool) {
        self.ref = ref; self.role = role; self.name = name; self.path = path; self.disabled = disabled
    }

    public static func parse(_ data: [String: Any]) -> DesktopFindMatch? {
        guard let m = data["match"] as? [String: Any], let ref = m["ref_id"] as? String else { return nil }
        return DesktopFindMatch(ref: ref, role: m["role"] as? String ?? "", name: m["name"] as? String ?? "",
                                path: m["path"] as? [String] ?? [],
                                disabled: (m["states"] as? [String] ?? []).contains("disabled"))
    }
}
