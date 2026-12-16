import Foundation

/// Which element numbers a batch of actions refers to.
public enum LabelUse {
    /// The label numbers `actions` use. A grid cell (`numbered` while a grid is shown) names a place, not a label.
    public static func numbers(_ actions: [Action], overlay: OverlayState) -> Set<Int> {
        var used = Set<Int>()
        func add(_ n: Int) { used.insert(n) }
        func target(_ t: MoveTarget) {
            switch t {
            case .label(let n): add(n)
            case .numbered(let n): if case .grid = overlay {} else { add(n) }
            default: break
            }
        }
        func element(_ t: ElementTarget) { if case .label(let n) = t { add(n) } }
        for action in actions {
            switch action {
            case .click(.label(let n), _, _): add(n)
            case .click(.numbered(let n), _, _): target(.numbered(n))
            case .moveCursor(let t): target(t)
            case .drag(let a, let b): target(a); target(b)
            case .setValue(let t, _), .typeInto(let t, _), .clearField(let t), .selectOption(let t, _), .setChecked(let t, _),
                 .setExpanded(let t, _), .focusElement(let t), .scrollTo(let t), .scrollIn(let t, _, _), .readValue(let t): element(t)
            case .waitFor(.element(let t, _), _): element(t)
            default: break
            }
        }
        return used
    }
}
