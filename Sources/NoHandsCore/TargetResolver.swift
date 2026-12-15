import Foundation
import CoreGraphics

public enum TargetResolution: Equatable, Sendable { case point(CGPoint), failure(String) }

/// What a name finds (`TargetResolver.lookup`): the element a click presses (nil when none matches or a near miss
/// names two titles) and every element the name could mean (the pressed one first; more when the name is ambiguous).
public struct NameLookup: Equatable, Sendable {
    public var element: UIElementInfo?
    public var candidates: [UIElementInfo]
}

/// Resolves click/move targets to screen points (CG coordinates) at execution time.
public enum TargetResolver {
    // Two names, not an overload: `.numbered(1)` would be ambiguous between ClickTarget and MoveTarget.
    public static func resolveClick(_ t: ClickTarget, overlay: OverlayState, cursor: CGPoint,
                                    elements: [UIElementInfo], screens: [CGRect] = [],
                                    labels: [Int: UIElementInfo]? = nil) -> TargetResolution {
        switch t {
        case .label(let n): return snapshotLabel(n, labels: labels, screens: screens)
        case .cursor: return .point(cursor)
        case .point(let p): return .point(p)
        case .numbered(let n): return numbered(n, overlay: overlay, screens: screens)
        case .element(let name): return element(name, in: elements, screens: screens, labels: labels)
        }
    }

    public static func resolveMove(_ t: MoveTarget, overlay: OverlayState, cursor: CGPoint,
                                   elements: [UIElementInfo], screens: [CGRect] = [],
                                   labels: [Int: UIElementInfo]? = nil) -> TargetResolution {
        switch t {
        case .label(let n): return snapshotLabel(n, labels: labels, screens: screens)
        case .point(let p): return .point(p)
        case .numbered(let n): return numbered(n, overlay: overlay, screens: screens)
        case .element(let name): return element(name, in: elements, screens: screens, labels: labels)
        case .relative(let dx, let dy): return .point(CGPoint(x: cursor.x + CGFloat(dx), y: cursor.y + CGFloat(dy)))
        case .screenCenter:
            guard let screen = screens.first(where: { $0.contains(cursor) }) ?? screens.first else { return .failure("no screen") }
            return .point(CGPoint(x: screen.midX, y: screen.midY))
        }
    }

    /// `.label(n)` resolves ONLY against the snapshot the LLM was shown; never against a grid or the overlay.
    private static func snapshotLabel(_ n: Int, labels: [Int: UIElementInfo]?, screens: [CGRect]) -> TargetResolution {
        guard let e = labels?[n] else { return .failure("no label \(n)") }
        return .point(e.clickPoint(screens: screens))
    }

    private static func numbered(_ n: Int, overlay: OverlayState, screens: [CGRect]) -> TargetResolution {
        switch overlay {
        case .none: return .failure("no grid or labels shown")
        case .grid(let g):
            guard let c = g.center(of: n) else { return .failure("no cell \(n)") }
            return .point(c)
        case .labels(let labels):
            guard let e = labels[n] else { return .failure("no label \(n)") }
            return .point(e.clickPoint(screens: screens))
        }
    }

    /// An exact title wins; then a position ("first video") over the list the model saw; then `LabelAssigner.match`
    /// (a near miss of one title, prefix, contains), so a video titled "Reacting to my first video" cannot take over
    /// "first video". A near miss of two titles clicks neither.
    private static func element(_ name: String, in elements: [UIElementInfo], screens: [CGRect],
                                labels: [Int: UIElementInfo]?) -> TargetResolution {
        let found = lookup(name, in: elements, labels: labels)
        if let e = found.element { return .point(e.clickPoint(screens: screens)) }
        if !found.candidates.isEmpty { return .failure("more than one element sounds like '\(name)': say its label number") }
        return .failure("no element named '\(name)'" + (OrdinalTarget.parse(name) == nil ? "" : "; say its label number from the list"))
    }

    /// How many titles `lookup` collects for an ambiguous name.
    static let candidateLimit = 20

    /// The element a click by `name` presses, and every element the name could mean (NH-217). The click and
    /// `IrreversibleGuard` both use it, so the guard judges the element the click presses. The order: an exact title,
    /// a position over the shown labels, then `LabelAssigner.match`. When the matching tier names more than one title
    /// (a prefix or contains of several, or a near miss of two, which presses nothing), `candidates` holds the first
    /// element of each, found by matching again with the titles already found left out.
    public static func lookup(_ name: String, in elements: [UIElementInfo], labels: [Int: UIElementInfo]? = nil) -> NameLookup {
        if let e = LabelAssigner.find(exactly: name, in: elements) { return NameLookup(element: e, candidates: [e]) }
        if let ordinal = OrdinalTarget.parse(name) {
            let shown = labels ?? LabelAssigner.assign(elements)
            if let n = ordinal.label(in: shown), let e = shown[n] { return NameLookup(element: e, candidates: [e]) }
        }
        guard let first = LabelAssigner.match(named: name, in: elements) else { return NameLookup(element: nil, candidates: []) }
        let pressed = first.unique || first.tier != .near ? first.element : nil
        guard !first.unique else { return NameLookup(element: pressed, candidates: [first.element]) }
        var candidates = [first.element]
        var seen: Set<[String]> = [LabelAssigner.comparable(first.element.title)]
        var rest = elements.filter { !seen.contains(LabelAssigner.comparable($0.title)) }
        while candidates.count < candidateLimit, let next = LabelAssigner.match(named: name, in: rest), next.tier == first.tier {
            candidates.append(next.element)
            seen.insert(LabelAssigner.comparable(next.element.title))
            rest = rest.filter { !seen.contains(LabelAssigner.comparable($0.title)) }
        }
        return NameLookup(element: pressed, candidates: candidates)
    }
}
