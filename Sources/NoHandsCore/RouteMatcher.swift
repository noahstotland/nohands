import Foundation

/// A saved route that applies to a new request, with the spoken values for its slots.
public struct RouteMatch: Equatable, Sendable {
    public var route: Route
    public var compiled: CompiledRoute
    public var values: [String]
    public init(route: Route, compiled: CompiledRoute, values: [String]) {
        self.route = route; self.compiled = compiled; self.values = values
    }
}

/// Decides whether a compiled route applies to a request (NH-213). Exact only: the goal must equal the saved one
/// outside its slots, after the grammar's normalization. A wrong replay is worse than a model call.
public enum RouteMatcher {
    /// The goal's words: each as said (`.,!?` dropped) and normalized as the grammar does.
    static func tokens(_ goal: String) -> [(raw: String, norm: String)] {
        goal.split(whereSeparator: \.isWhitespace).compactMap { word in
            let raw = String(word).filter { !".,!?".contains($0) }
            guard let norm = CommandGrammar.normalize(raw).first else { return nil }
            return (raw, norm)
        }
    }

    /// The slot values when `goal` equals `pattern` outside its slots, each slot taking one or more words; nil when it
    /// does not, or when it could match in more than one way.
    public static func values(goal: String, pattern: [String]) -> [String]? {
        let words = tokens(goal)
        var found: [[Int: String]] = []
        func walk(_ p: Int, _ w: Int, _ taken: [Int: String]) {
            guard found.count < 2 else { return }
            if p == pattern.count { if w == words.count { found.append(taken) }; return }
            if let slot = CompiledRoute.slotWord(pattern[p]) {
                // At least one word for this slot, and one for every word of the pattern still to come.
                guard w < words.count else { return }
                for end in (w + 1)...words.count {
                    var next = taken
                    next[slot] = words[w..<end].map(\.raw).joined(separator: " ")
                    walk(p + 1, end, next)
                }
            } else if w < words.count, words[w].norm == pattern[p] {
                walk(p + 1, w + 1, taken)
            }
        }
        walk(0, 0, [:])
        guard found.count == 1, let one = found.first else { return nil }
        // Slots are numbered from 0 in the pattern, so the values are in slot order with none missing.
        let ordered = (0..<one.count).compactMap { one[$0] }
        return ordered.count == one.count ? ordered : nil
    }

    /// The newest route whose compiled part applies: the goal matches its pattern, it has fewer steps than the task
    /// may take, and the task starts where it did (the same front app, and the same host when it was recorded on a
    /// page). The start is not checked when the route's first action opens its own place.
    public static func match(goal: String, app: String, url: String?, maxSteps: Int, in routes: [Route]) -> RouteMatch? {
        for route in routes.reversed() {
            guard let compiled = route.compiled, compiled.steps.count < maxSteps,
                  let values = values(goal: goal, pattern: compiled.pattern), values.count == compiled.slots,
                  zip(values, compiled.slotWords).allSatisfy({ fits($0, recorded: $1) }), startsHere(compiled, app: app, url: url) else { continue }
            return RouteMatch(route: route, compiled: compiled, values: values)
        }
        return nil
    }

    /// Whether some compiled route could apply to `goal` by its words alone, before the screen is read (plan L9): the
    /// local path reads the screen for a replay only when this holds. `match` still decides, with the screen.
    public static func mayMatch(goal: String, in routes: [Route]) -> Bool {
        routes.contains { route in
            guard let compiled = route.compiled, let values = values(goal: goal, pattern: compiled.pattern) else { return false }
            return values.count == compiled.slots && zip(values, compiled.slotWords).allSatisfy { fits($0, recorded: $1) }
        }
    }

    /// Words that join a second instruction on ("…and play the first one"): a slot value never holds one.
    static let joiners: Set<String> = ["and", "then", "also", "after", "before", "but", "plus", "to", "saying", "that", "with"]

    /// A spoken value for a slot that had `recorded` words: at most `CompiledRoute.extraWords` more, and no joining
    /// word, so a slot at the end of the pattern cannot take a second instruction with it.
    static func fits(_ value: String, recorded: Int) -> Bool {
        let words = CommandGrammar.normalize(value)
        return words.count <= recorded + CompiledRoute.extraWords && joiners.isDisjoint(with: words)
    }

    static func startsHere(_ route: CompiledRoute, app: String, url: String?) -> Bool {
        if let first = route.steps.first?.actions.first?.kind, [.openURL, .openApp, .searchSite].contains(first) { return true }
        guard route.start.app.caseInsensitiveCompare(app) == .orderedSame else { return false }
        return route.start.host == nil || RouteMemory.host(of: url) == route.start.host
    }
}
