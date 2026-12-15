import Foundation

/// One element the hit test read: the element at a point, or one of its parents.
public struct HitNode: Equatable, Sendable {
    public var role: String
    public var subrole: String?
    public var title: String?
    public var description: String?
    /// Read for static text only (its text is its value).
    public var value: String?

    public init(role: String, subrole: String? = nil, title: String? = nil, description: String? = nil, value: String? = nil) {
        self.role = role; self.subrole = subrole; self.title = title; self.description = description; self.value = value
    }
}

/// What a press at a point lands on: its role, subrole and press title, and whether it sits in a tab.
public struct HitElement: Equatable, Sendable {
    public var role: String
    public var subrole: String?
    public var title: String?
    public var inTab: Bool

    public init(role: String, subrole: String? = nil, title: String? = nil, inTab: Bool = false) {
        self.role = role; self.subrole = subrole; self.title = title; self.inTab = inTab
    }
}

/// What the hit test found in one app at a point: an element, or nothing it could read (it failed or timed out).
public enum PointHit: Equatable, Sendable {
    case unreadable
    case element(HitElement)
}

/// The point-click rule (NH-217). A click at a point, at the cursor, on a grid cell, a drag's end or a mouse release
/// in a model step is judged by what the hit test finds there: a window's close, minimize or zoom button or a tab's
/// close box is refused unless the request asks for it, a button whose title names a guarded verb is asked about as a
/// named click is, and a point nothing could be read at gets the strictest rule that holds in every app.
public enum PointClickGuard {
    /// How many nodes (the hit element and its parents) the Mac side reads.
    public static let chainDepth = 6

    /// Roles whose title names what a press does; climbing stops at the first.
    static let pressRoles: Set<String> = ["AXButton", "AXPopUpButton", "AXMenuButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXRadioButton"]
    /// Roles whose title never names a control to press: climbing stops below them.
    public static let containerRoles: Set<String> = ["AXWindow", "AXApplication", "AXSheet", "AXWebArea", "AXDrawer", "AXScrollArea"]

    /// The element a press at the point lands on, from the hit element and its parents (`chain`, hit element first):
    /// the first press role below a container gives the role, subrole and title (an icon inside "Send" must not hide
    /// it); else the hit element does, with the first title seen. A tab above it marks it `inTab`.
    public static func element(from chain: [HitNode]) -> HitElement {
        let nodes = chain.prefix { !containerRoles.contains($0.role) }
        func name(_ n: HitNode) -> String? {
            n.title.flatMap(nonBlank) ?? n.description.flatMap(nonBlank) ?? (n.role == "AXStaticText" ? n.value.flatMap(nonBlank) : nil)
        }
        let index = nodes.firstIndex { pressRoles.contains($0.role) }
        let above = chain.dropFirst((index ?? 0) + 1)
        let inTab = above.contains(where: isTab)
        guard let index else {
            guard let first = chain.first else { return HitElement(role: "") }
            return HitElement(role: first.role, subrole: first.subrole, title: nodes.lazy.compactMap(name).first, inTab: inTab)
        }
        let press = nodes[index]
        return HitElement(role: press.role, subrole: press.subrole, title: name(press), inTab: inTab)
    }

    /// A browser tab: role `AXTab`, or a radio button with the tab subrole.
    static func isTab(_ n: HitNode) -> Bool { n.role == "AXTab" || n.subrole == "AXTabButton" }

    private static func nonBlank(_ s: String) -> String? { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : s }

    /// The window and tab controls the rule refuses unless asked for.
    enum Kind: Equatable {
        case windowClose, minimize, zoom, tabClose

        var reason: String {
            switch self {
            case .windowClose: "blocked: the click lands on a window's close button, not allowed for this request"
            case .minimize: "blocked: the click lands on a window's minimize button, not allowed for this request"
            case .zoom: "blocked: the click lands on a window's zoom button, not allowed for this request"
            case .tabClose: "blocked: the click lands on a tab's close box, not allowed for this request"
            }
        }
    }

    /// Which window or tab control `e` is, by subrole for a window's buttons and by role and name for a tab's close
    /// box (never by position); nil for anything else. A plain "Close" outside a tab is a banner's or dialog's own
    /// close control, which the tab rules tell the model to use.
    static func kind(_ e: HitElement) -> Kind? {
        switch e.subrole {
        case "AXCloseButton": return e.inTab ? .tabClose : .windowClose
        case "AXMinimizeButton": return .minimize
        case "AXZoomButton", "AXFullScreenButton": return .zoom
        default: break
        }
        guard e.role == "AXButton" else { return nil }
        let name = (e.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name == "close tab" || name.hasPrefix("close tab ") { return .tabClose }
        return e.inTab && ["close", "×", "x", "✕"].contains(name) ? .tabClose : nil
    }

    static let minimizeWords: Set<String> = ["minimize", "minimizes", "minimizing", "minimized", "minimise", "minimises",
                                             "minimising", "minimised", "hide", "hides", "hiding"]
    static let zoomWords: Set<String> = ["zoom", "zooms", "zooming", "maximize", "maximizes", "maximizing", "maximise",
                                         "maximises", "maximising", "fullscreen"]

    /// Whether the goal asks for what pressing `kind` does; a word after a negation asks for nothing.
    static func allows(_ kind: Kind, goal: String) -> Bool {
        let words = IrreversibleGuard.goalVerbs(goal)
        switch kind {
        case .windowClose, .tabClose: return ShortcutGuard.allowsClose(goal: goal)
        case .minimize: return !minimizeWords.isDisjoint(with: words)
        case .zoom: return !zoomWords.isDisjoint(with: words) || words.isSuperset(of: ["full", "screen"])
        }
    }

    /// What the user is asked to confirm for a point nothing could be read at.
    public static let unknownClick = "unknown click"
    static let unreadableReason = "blocked: the element at that point could not be read"

    public enum Verdict: Equatable, Sendable {
        case run
        /// The verbs for "say yes to …", joined with " and ".
        case ask(String)
        /// The step's failure.
        case refuse(String)
    }

    /// The verdict on a step's presses at points. `hits` holds one list per press point: what the hit test found in
    /// each app it read there (the window's owner, and the front app when that differs). Every hit is judged and the
    /// strictest wins: a refusal, else every verb to ask about, in order, else run. `confirmed`: the verbs the user
    /// already said yes to. `pointLike`: a point, cursor, grid cell, drag end or release, where the element is not
    /// known from the walk; only then does a point with nothing readable get the strictest rule (refused, or asked
    /// about as an unknown click when the request allows closing).
    public static func verdict(_ hits: [[PointHit]], goal: String, confirmed: Set<String> = [], pointLike: Bool) -> Verdict {
        let press = PressGuard(goal: goal, confirmed: confirmed)
        var asked: [String] = []
        func ask(_ verb: String) { if !confirmed.contains(verb), !asked.contains(verb) { asked.append(verb) } }
        for point in hits {
            let read = point.compactMap { hit -> HitElement? in if case .element(let e) = hit { e } else { nil } }
            if read.isEmpty, pointLike, !point.isEmpty {
                guard ShortcutGuard.allowsClose(goal: goal) else { return .refuse(unreadableReason) }
                ask(unknownClick)
            }
            for e in read {
                if let kind = kind(e), !allows(kind, goal: goal) { return .refuse(kind.reason) }
                if let verb = IrreversibleGuard.unconfirmed(title: e.title, guard: press) { ask(verb) }
            }
        }
        return asked.isEmpty ? .run : .ask(asked.joined(separator: " and "))
    }
}
