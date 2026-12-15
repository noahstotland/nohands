import Foundation
import CoreGraphics

public struct UIElementInfo: Equatable, Sendable {
    public var id: Int
    public var frame: CGRect
    public var title: String
    public var role: String
    /// agent-desktop's qualified ref (`@s8f3k2p9:e5`) when the element came from a harness snapshot.
    public var ref: String?
    /// Current value (a field's text, a checkbox's 1/0) when the snapshot reported one.
    public var value: String?
    /// agent-desktop state tokens: checked, selected, disabled, expanded, collapsed, focused, offscreen, …
    public var states: [String]
    /// The words just before a generic link or button on a web page, or before an untitled control
    /// (`PageText.near`); nil elsewhere.
    public var near: String?
    /// Where the native walk found it: listing order puts overlays first, then the focused window, then the rest.
    public var surface: ElementSurface
    /// The Accessibility subrole as the walk read it, `""` when the element has none; nil when it could not be read or
    /// the source does not report one (agent-desktop). Unknown is the default, so the press check fails closed (NH-222).
    public var subrole: String?
    /// A tab is among its ancestors: a "Close" button here is the tab's close box (NH-222).
    public var inTab: Bool

    public init(id: Int, frame: CGRect, title: String, role: String,
                ref: String? = nil, value: String? = nil, states: [String] = [], near: String? = nil,
                surface: ElementSurface = .focusedWindow, subrole: String? = nil, inTab: Bool = false) {
        self.subrole = subrole
        self.inTab = inTab
        self.near = near
        self.surface = surface
        self.id = id
        self.frame = frame
        self.title = title
        self.role = role
        self.ref = ref
        self.value = value
        self.states = states
    }
}

/// The part of the screen an element sits on, in listing order.
public enum ElementSurface: Int, Comparable, Sendable {
    /// An open sheet, popover or menu: it takes the clicks, so it is listed first.
    case overlay
    case focusedWindow
    case otherWindow
    public static func < (a: ElementSurface, b: ElementSurface) -> Bool { a.rawValue < b.rawValue }
}

public enum LabelAssigner {
    static let rowTolerance: CGFloat = 8

    /// Dedupes by frame (first wins), then orders: menu-bar items first (so a cap never cuts "click edit"), then
    /// overlays, the focused window and other windows, each top-to-bottom then left-to-right (row tolerance 8 pt).
    public static func ordered(_ elements: [UIElementInfo]) -> [UIElementInfo] {
        var seen: Set<CGRectKey> = []
        let unique = elements.filter { seen.insert(CGRectKey($0.frame)).inserted }
        let ranked = Dictionary(grouping: unique) { isMenuBarItem($0) ? 0 : 1 + $0.surface.rawValue }
        return ranked.keys.sorted().flatMap { readingOrder(ranked[$0] ?? []) }
    }

    /// `ordered`, capped at `limit`, numbered from 1.
    public static func assign(_ elements: [UIElementInfo], limit: Int = 200) -> [Int: UIElementInfo] {
        var result: [Int: UIElementInfo] = [:]
        for (i, e) in ordered(elements).prefix(max(0, limit)).enumerated() { result[i + 1] = e }
        return result
    }

    /// Rows top to bottom (a new row when y is >= tolerance below the row's first element), each left to right;
    /// ties keep their input order.
    static func readingOrder(_ unique: [UIElementInfo]) -> [UIElementInfo] {
        let byY = unique.enumerated().sorted {
            $0.element.frame.minY != $1.element.frame.minY
                ? $0.element.frame.minY < $1.element.frame.minY
                : $0.offset < $1.offset
        }.map(\.element)
        var rowsList: [[UIElementInfo]] = []
        var anchorY: CGFloat = 0
        for e in byY {
            if !rowsList.isEmpty, e.frame.minY - anchorY < rowTolerance {
                rowsList[rowsList.count - 1].append(e)
            } else {
                rowsList.append([e])
                anchorY = e.frame.minY
            }
        }
        return rowsList.flatMap { row in
            row.enumerated().sorted {
                $0.element.frame.minX != $1.element.frame.minX
                    ? $0.element.frame.minX < $1.element.frame.minX
                    : $0.offset < $1.offset
            }.map(\.element)
        }
    }

    /// A top-level item of the app's menu bar (native role `AXMenuBarItem`). agent-desktop's `menuitem` is not one.
    public static func isMenuBarItem(_ element: UIElementInfo) -> Bool {
        var role = element.role.lowercased()
        if role.hasPrefix("ax") { role.removeFirst(2) }
        return role == "menubaritem"
    }

    /// Renumbers from 1 with the page's elements first, in their order, and the menu-bar items after them, so the
    /// element list's cap cuts the menu bar and a model copying the first numbers it sees lands on the page.
    public static func menuBarLast(_ labels: [Int: UIElementInfo]) -> [Int: UIElementInfo] {
        let ordered = labels.keys.sorted().compactMap { labels[$0] }
        let sorted = ordered.filter { !isMenuBarItem($0) } + ordered.filter(isMenuBarItem)
        return Dictionary(uniqueKeysWithValues: sorted.enumerated().map { ($0.offset + 1, $0.element) })
    }

    /// Only an exact (case-insensitive) title match; nil if none.
    public static func find(exactly name: String, in elements: [UIElementInfo]) -> UIElementInfo? {
        let q = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nil }
        return elements.first { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == q }
    }

    /// `match(named:in:)`'s element, except a near miss of more than one title (nil). Exact, then a unique near miss,
    /// then prefix, then contains.
    public static func find(named name: String, in elements: [UIElementInfo]) -> UIElementInfo? {
        guard let m = match(named: name, in: elements), m.unique || m.tier != .near else { return nil }
        return m.element
    }

    /// Words that name what kind of element it is, dropped from the end of a name that matched nothing ("send button").
    static let roleWords: Set<String> = ["button", "link", "field", "checkbox", "icon"]
    /// Prefix and contains need a name this long: "click a" must not click the first title with an "a" in it.
    static let minimumLooseLength = 3

    /// Ranks the elements by title for a spoken name: an exact title (the first in walk order), then a near miss
    /// (`NearMatch` over the titles; elements with the same title count as one; a title that names an irreversible verb, a
    /// hard word such as close or quit, or a button hard to take back such as Reset or Don't Save is never a near
    /// candidate), then a title that starts with the name, then one that contains it. A
    /// near miss of two titles is not `unique` and does not stop the prefix and contains tiers. A name ending in a role
    /// word ("button") is tried again without it when nothing matched. Titles and names compare lowercased, diacritics
    /// folded, letters and digits only.
    public static func match(named name: String, in elements: [UIElementInfo]) -> NameMatch? {
        let words = comparable(name)
        guard !words.isEmpty else { return nil }
        if let m = rank(words.joined(separator: " "), elements) { return m }
        guard words.count > 1, let last = words.last, roleWords.contains(last) else { return nil }
        return rank(words.dropLast().joined(separator: " "), elements)
    }

    private static func rank(_ q: String, _ elements: [UIElementInfo]) -> NameMatch? {
        let titled = elements.map { ($0, comparable($0.title).joined(separator: " ")) }
        func distinct(_ hits: [(UIElementInfo, String)]) -> Bool { Set(hits.map(\.1)).count == 1 }
        let exact = titled.filter { $0.1 == q }
        if let first = exact.first { return NameMatch(element: first.0, tier: .exact, unique: distinct(exact)) }
        var ambiguous: NameMatch?
        let named = titled.filter { !$0.1.isEmpty && !nearRefused($0.1) }
        var firstOfTitle: [String: UIElementInfo] = [:]
        for (e, t) in named where firstOfTitle[t] == nil { firstOfTitle[t] = e }
        let candidates = firstOfTitle.keys.sorted().map { NearMatch.Candidate(phrase: $0, payload: firstOfTitle[$0]!) }
        if let hit = NearMatch.best(heard: q, among: candidates, strictness: .name) {
            return NameMatch(element: hit.candidate.payload, tier: .near, unique: true)
        }
        if let near = NearMatch.close(q, candidates, .name).min(by: { $0.1 < $1.1 }) {
            ambiguous = NameMatch(element: near.0.payload, tier: .near, unique: false)
        }
        if q.count >= minimumLooseLength {
            let prefix = titled.filter { $0.1.hasPrefix(q) }
            if let first = prefix.first { return NameMatch(element: first.0, tier: .prefix, unique: distinct(prefix)) }
            let contains = titled.filter { $0.1.contains(q) }
            if let first = contains.first { return NameMatch(element: first.0, tier: .contains, unique: distinct(contains)) }
        }
        return ambiguous
    }

    /// Buttons whose press is hard to take back but that the guards don't list: never reached by a near miss.
    private static let nearRefusedWords: Set<String> = [
        "cancel", "replace", "overwrite", "reset", "leave", "block", "allow", "discard", "revert", "restart", "shutdown", "uninstall", "logout", "merge",
    ]
    private static let nearRefusedPhrases: [[String]] = [
        ["sign", "out"], ["sign", "off"], ["log", "out"], ["log", "off"], ["shut", "down"], ["don't", "save"], ["don", "t", "save"], ["dont", "save"],
    ]

    /// Titles a near miss never reaches: they send, delete, pay, close, quit or can't be taken back, so they need the
    /// exact name.
    static func nearRefused(_ title: String) -> Bool {
        let words = title.split(separator: " ").map(String.init)
        return IrreversibleGuard.namesVerb(words) || !CommandGrammar.hardWords.isDisjoint(with: words)
            || !nearRefusedWords.isDisjoint(with: words)
            || nearRefusedPhrases.contains { p in words.indices.contains { words[$0...].starts(with: p) } }
    }

    /// Lowercased, diacritics folded, every run of non-letters-or-digits a word break ("Save As…" is "save as").
    static func comparable(_ text: String) -> [String] {
        let folded = text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        return folded.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'") })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }.filter { !$0.isEmpty }
    }
}

/// How a spoken name found an element: the tier that hit and whether that tier pointed at one title only.
public struct NameMatch: Equatable, Sendable {
    public enum Tier: Equatable, Sendable { case exact, near, prefix, contains }
    public let element: UIElementInfo
    public let tier: Tier
    public let unique: Bool
}

/// A frame as a set key (dedupe by exact frame).
private struct CGRectKey: Hashable {
    let x, y, w, h: CGFloat
    init(_ r: CGRect) { (x, y, w, h) = (r.minX, r.minY, r.width, r.height) }
}
