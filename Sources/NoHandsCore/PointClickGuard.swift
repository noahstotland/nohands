import Foundation
import CoreGraphics

/// One element the hit test read: the element at a point, or one of its parents.
public struct HitNode: Equatable, Sendable {
    public var role: String
    public var subrole: String?
    public var title: String?
    public var description: String?
    /// Read for static text only (its text is its value).
    public var value: String?
    /// False when the subrole read failed (timed out), as opposed to the element having none.
    public var subroleKnown: Bool

    public init(role: String, subrole: String? = nil, title: String? = nil, description: String? = nil, value: String? = nil,
                subroleKnown: Bool = true) {
        self.role = role; self.subrole = subrole; self.title = title; self.description = description; self.value = value
        self.subroleKnown = subroleKnown
    }
}

/// What a press lands on: its role, subrole and press title, and whether it sits in a tab. Read live by the hit test,
/// or known from the walk for a press by label or name (NH-222).
public struct HitElement: Equatable, Sendable {
    public var role: String
    public var subrole: String?
    public var title: String?
    public var inTab: Bool
    /// False when the subrole could not be read (a listed element whose read failed, or agent-desktop, which does not
    /// report one): such a button may be a window's button.
    public var subroleKnown: Bool
    /// Inside a text field (a field, or text or a group in one, with no button between): a click there focuses the
    /// field, so its name presses nothing.
    public var inField: Bool
    /// False for a known element no live hit test can read: it has no frame, or agent-desktop marks it `offscreen`.
    public var canHitTest: Bool

    public init(role: String, subrole: String? = nil, title: String? = nil, inTab: Bool = false, subroleKnown: Bool = true,
                inField: Bool = false, canHitTest: Bool = true) {
        self.role = role; self.subrole = subrole; self.title = title; self.inTab = inTab; self.subroleKnown = subroleKnown
        self.inField = inField; self.canHitTest = canHitTest
    }

    /// What the walk knows about a listed element.
    public init(_ e: UIElementInfo) {
        self.init(role: e.role, subrole: e.subrole, title: e.title, inTab: e.inTab, subroleKnown: e.subrole != nil,
                  inField: PointClickGuard.textEntryRoles.contains(PointClickGuard.plain(e.role)),
                  canHitTest: e.frame != .zero && !e.states.contains("offscreen"))
    }

    /// A button (any naming) whose subrole is unknown and that a live hit test could read: it may be a window's button,
    /// so it cannot settle a press alone. One no hit test can read (no frame, off screen) is judged by its name only: a
    /// window's buttons are on screen with their window, and AX's names for them are checked (`kind`).
    var mayBeWindowButton: Bool { !subroleKnown && canHitTest && PointClickGuard.plain(role) == "button" }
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
            // Text or a group inside a field (a contenteditable's draft or label): the click focuses the field.
            let inField = nodes.contains { textEntryRoles.contains(plain($0.role)) }
            return HitElement(role: first.role, subrole: first.subrole, title: nodes.lazy.compactMap(name).first, inTab: inTab,
                              subroleKnown: first.subroleKnown, inField: inField)
        }
        let press = nodes[index]
        return HitElement(role: press.role, subrole: press.subrole, title: name(press), inTab: inTab, subroleKnown: press.subroleKnown)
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

    /// A role or subrole in plain form: lowercased with any `ax` prefix, `_`, `-` and spaces removed, so AX's names
    /// (`AXCloseButton`) and agent-desktop's (`close_button`, `button`) compare alike.
    public static func plain(_ name: String?) -> String {
        var n = (name ?? "").lowercased().filter { !"_- ".contains($0) }
        if n.hasPrefix("ax") { n.removeFirst(2) }
        return n
    }

    /// AX's own names for a window's buttons, used when the subrole is unknown (agent-desktop gives only the name).
    static let windowButtonNames: [String: Kind] = ["close button": .windowClose, "minimize button": .minimize,
                                                    "minimise button": .minimize, "zoom button": .zoom,
                                                    "full screen button": .zoom]

    /// Which window or tab control `e` is, by subrole for a window's buttons (by AX's own name for them when the
    /// subrole is unknown) and by role and name for a tab's close box (never by position); nil for anything else. A
    /// plain "Close" outside a tab is a banner's or dialog's own close control, which the tab rules tell the model to use.
    static func kind(_ e: HitElement) -> Kind? {
        switch plain(e.subrole) {
        case "closebutton": return e.inTab ? .tabClose : .windowClose
        case "minimizebutton": return .minimize
        case "zoombutton", "fullscreenbutton": return .zoom
        default: break
        }
        guard plain(e.role) == "button" else { return nil }
        let name = (e.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name == "close tab" || name.hasPrefix("close tab ") { return .tabClose }
        if !e.subroleKnown, let kind = windowButtonNames[name] { return kind == .windowClose && e.inTab ? .tabClose : kind }
        // A close box no hit test can read and whose tab is not known (agent-desktop may report a tab as a radio button)
        // counts as a tab's close box: refused unless the request has a close word.
        let closeNames: Set<String> = ["close", "×", "x", "✕"]
        if !e.subroleKnown, !e.canHitTest, closeNames.contains(name) { return .tabClose }
        return e.inTab && closeNames.contains(name) ? .tabClose : nil
    }

    /// Roles a click only focuses: their title names no press (a composer titled "Send a message" is not Send).
    static let textEntryRoles: Set<String> = ["textfield", "textarea", "searchfield", "combobox", "securetextfield"]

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

    /// A model step's `window` action (NH-231): minimize and maximize do what the minimize and zoom buttons do, so they
    /// need the same words in the request; restore and focus always run. Nil when every one is allowed.
    public static func windowActionBlocked(_ actions: [Action], goal: String) -> String? {
        for case .windowAction(let op, _, _) in actions {
            let kind: Kind
            switch op {
            case .minimize: kind = .minimize
            case .maximize: kind = .zoom
            case .restore, .focus: continue
            }
            if !allows(kind, goal: goal) { return "blocked: window \(op.rawValue) not allowed for this request" }
        }
        return nil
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

    /// The verdict on a step's presses, however each arrives (a point, a label, a name, AXPress, agent-desktop or a
    /// click fallback; NH-222). `hits` holds one list per press: what the hit test found in each app it read there (the
    /// window's owner, and the front app when that differs) and, for a known element, the element (`hits(known:at:)`).
    /// Every hit is judged and the strictest wins: a refusal, else every verb to ask about, in order, else run.
    /// `confirmed`: the verbs the user already said yes to. A press with nothing that settles it (an element whose
    /// subrole is known, whose role is not a button, or that AX's name says is a window button) gets the strictest rule (refused, or asked about as an unknown
    /// click when the request allows closing) when it is `pointLike` (a point, cursor, grid cell, drag end or release,
    /// where the element is not known from the walk) or holds a button whose subrole could not be read.
    public static func verdict(_ hits: [[PointHit]], goal: String, confirmed: Set<String> = [], pointLike: Bool) -> Verdict {
        let press = PressGuard(goal: goal, confirmed: confirmed)
        var asked: [String] = []
        func ask(_ verb: String) { if !confirmed.contains(verb), !asked.contains(verb) { asked.append(verb) } }
        for point in hits {
            let read = point.compactMap { hit -> HitElement? in if case .element(let e) = hit { e } else { nil } }
            // A button of unknown subrole is settled only by AX's own name for a window button (`kind`).
            let open = read.filter { $0.mayBeWindowButton && kind($0) == nil }
            if open.count == read.count, !point.isEmpty, pointLike || !open.isEmpty {
                guard ShortcutGuard.allowsClose(goal: goal) else { return .refuse(unreadableReason) }
                ask(unknownClick)
            }
            for e in read {
                if let kind = kind(e), !allows(kind, goal: goal) { return .refuse(kind.reason) }
                if e.inField || textEntryRoles.contains(plain(e.role)) { continue }
                if let verb = IrreversibleGuard.unconfirmed(title: e.title, guard: press) { ask(verb) }
            }
        }
        return asked.isEmpty ? .run : .ask(asked.joined(separator: " and "))
    }

    /// Where a live hit test can settle a known element: its centre, when it is a button whose subrole is unknown and it
    /// is on screen with a frame (NH-222); nil otherwise.
    public static func probe(for e: UIElementInfo) -> CGPoint? {
        guard HitElement(e).mayBeWindowButton else { return nil }
        return CGPoint(x: e.frame.midX, y: e.frame.midY)
    }

    /// The one list a press is judged by (NH-222): what the live hit test finds at `point` (a press at a point or a
    /// click fallback) or, with none, at `probe(for:)` of the known element; then the known element itself.
    public static func hits(known: UIElementInfo?, at point: CGPoint?, hitTest: (CGPoint) -> [PointHit]) -> [PointHit] {
        var out: [PointHit] = []
        if let at = point ?? known.flatMap(probe(for:)) { out += hitTest(at) }
        if let known { out.append(.element(HitElement(known))) }
        return out
    }
}
