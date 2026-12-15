import Foundation

public enum ReplayMove: Equatable, Sendable {
    /// Run this step through the loop's usual path (guards, executor, settle).
    case step(IntentStep)
    /// Wait `RouteReplay.lookMs` and read the screen again: a check not met yet, or a target not there yet.
    case look
    /// Every step ran and its check held; the string is the finish line.
    case finish(String)
    /// The replay ends here and the normal loop takes over; the string says why, in fixed words.
    case handOver(String)
}

/// Runs a compiled route as a pure state machine over observations (NH-213), as `PlanEngine` runs a plan. Each call
/// reads the previous step's check against the new screen, then emits the next step with every target bound to the
/// one element on this screen that matches it. It emits ordinary `Action`s only; the runner sends them through the
/// same guards and executor as a model step.
public struct RouteReplay: Sendable {
    public static let lookMs = 1000
    /// Failed replays in a row that drop a route.
    public static let maxFailures = 2

    public let route: CompiledRoute
    public let values: [String]
    /// Steps emitted so far.
    public private(set) var emitted = 0
    private var checking = false
    private var looked = false

    public init(route: CompiledRoute, values: [String]) { self.route = route; self.values = values }

    public mutating func next(_ o: ScreenObservation) -> ReplayMove {
        if checking {
            if route.steps[emitted - 1].check.holds(o, values: values) {
                checking = false
                looked = false
            } else if !looked {
                looked = true
                return .look
            } else {
                return .handOver("route step \(emitted) did not reach its check")
            }
        }
        guard emitted < route.steps.count else { return .finish(route.done) }
        let step = route.steps[emitted]
        var actions: [Action] = []
        for a in step.actions {
            guard let action = a.action(on: o, values: values) else {
                if !looked { looked = true; return .look }
                return .handOver("route step \(emitted + 1) found no unique target")
            }
            actions.append(action)
        }
        emitted += 1
        checking = true
        looked = false
        return .step(IntentStep(intent: step.intent, status: .continue, actions: actions))
    }

    /// The route after a replay that handed over: one more failure, or nil when that makes `maxFailures` (drop it).
    public static func failed(_ route: Route) -> Route? {
        guard var compiled = route.compiled, compiled.failures + 1 < maxFailures else { return nil }
        compiled.failures += 1
        var out = route
        out.compiled = compiled
        return out
    }

    /// The route after a replay that ran every step: its failure count back to 0.
    public static func succeeded(_ route: Route) -> Route {
        var out = route
        out.compiled?.failures = 0
        return out
    }
}

/// Role names compared across harnesses: `AXButton` and `button` are the same.
enum RouteRole {
    static func bare(_ role: String) -> String {
        let r = role.lowercased()
        return r.hasPrefix("ax") ? String(r.dropFirst(2)) : r
    }
}

extension RouteTarget {
    /// The element number this target is on `o`: the `index`-th of the elements with its role and (filled) title,
    /// only when there are exactly `count` of them. Anything else is no target, never a guess.
    func number(in o: ScreenObservation, values: [String]) -> Int? {
        guard let filled = RouteFill.fill(title, values) else { return nil }
        let wanted = PlanText.fold(filled), role = RouteRole.bare(self.role)
        guard !wanted.isEmpty else { return nil }
        let same = o.elements.filter { RouteRole.bare($0.role) == role && PlanText.fold($0.title) == wanted }
        guard same.count == count, index < same.count else { return nil }
        return same[index].number
    }
}

extension RouteCheck {
    public func holds(_ o: ScreenObservation, values: [String]) -> Bool {
        if kind == .mediaPlaying { return o.media == .playing }
        guard let t = RouteFill.fill(text, values) else { return false }
        func contains(_ s: String?) -> Bool { s?.range(of: t, options: .caseInsensitive) != nil }
        func present() -> Bool {
            let wanted = PlanText.fold(t), r = RouteRole.bare(role ?? "")
            return o.elements.contains { RouteRole.bare($0.role) == r && PlanText.fold($0.title) == wanted }
        }
        switch kind {
        case .app: return o.app.caseInsensitiveCompare(t) == .orderedSame
        case .url:
            guard let key = RouteCompiler.urlKey(o.url)?.lowercased() else { return false }
            let want = t.lowercased()
            return key == want || key.hasPrefix(want + "/")
        case .title: return contains(o.windowTitle)
        case .appeared: return present()
        case .gone: return !present()
        case .focusedValue: return contains(o.elements.first { $0.states.contains("focused") }?.value)
        case .mediaPlaying: return o.media == .playing
        }
    }
}

extension RouteAction {
    /// The action this step runs on `o`, or nil when a target is not on it uniquely or the address cannot be made.
    func action(on o: ScreenObservation, values: [String]) -> Action? {
        func value() -> String? { slot.flatMap { $0 < values.count ? values[$0] : nil } }
        func label() -> ElementTarget? { target?.number(in: o, values: values).map { .label($0) } }
        func name() -> String? { text.flatMap { RouteFill.fill($0, values) } }
        switch kind {
        case .click:
            guard let n = target?.number(in: o, values: values) else { return nil }
            return .click(.label(n), button: button ?? .left, count: count ?? 1)
        case .typeText: return value().map { .typeText($0) }
        case .typeInto: guard let t = label(), let v = value() else { return nil }; return .typeInto(t, v)
        case .setValue: guard let t = label(), let v = value() else { return nil }; return .setValue(t, v)
        case .pressKey: return key.map { .pressKey($0) }
        case .openURL: return text.flatMap { RouteFill.url($0, values) }.map { .openURL($0, app: app) }
        case .openApp: return name().map { .openApp($0) }
        case .search: return value().map { .search($0) }
        case .searchSite: guard let v = value(), let site else { return nil }; return .searchSite(v, site: site)
        case .findOnPage: return value().map { .findOnPage($0, movePointer: false) }
        case .menuItem: return name().map { .menuItem($0, exact: exact ?? false) }
        case .scroll: guard let direction, let amount else { return nil }; return .scroll(direction, amount: amount)
        case .wait: return ms.map { .wait(ms: $0) }
        case .waitForMedia: return ms.map { .waitFor(.mediaPlaying, timeoutMs: $0) }
        case .focus: return label().map { .focusElement($0) }
        case .setChecked: return label().map { .setChecked($0, on) }
        case .setExpanded: guard let t = label(), let on else { return nil }; return .setExpanded(t, on)
        case .scrollTo: return label().map { .scrollTo($0) }
        case .clearField: return label().map { .clearField($0) }
        case .selectOption: guard let t = label(), let option = value() ?? name() else { return nil }; return .selectOption(t, option)
        case .clickIn: guard let surface, let n = name() else { return nil }; return .clickIn(surface, name: n)
        }
    }
}
