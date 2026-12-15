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

    public init(id: Int, frame: CGRect, title: String, role: String,
                ref: String? = nil, value: String? = nil, states: [String] = [], near: String? = nil,
                surface: ElementSurface = .focusedWindow) {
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

    /// Exact (case-insensitive) title match first, then prefix, then contains; nil if none.
    public static func find(named name: String, in elements: [UIElementInfo]) -> UIElementInfo? {
        let q = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nil }
        let titled = elements.map { ($0, $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
        if let m = titled.first(where: { $0.1 == q }) { return m.0 }
        if let m = titled.first(where: { $0.1.hasPrefix(q) }) { return m.0 }
        if let m = titled.first(where: { $0.1.contains(q) }) { return m.0 }
        return nil
    }
}

/// A frame as a set key (dedupe by exact frame).
private struct CGRectKey: Hashable {
    let x, y, w, h: CGFloat
    init(_ r: CGRect) { (x, y, w, h) = (r.minX, r.minY, r.width, r.height) }
}
