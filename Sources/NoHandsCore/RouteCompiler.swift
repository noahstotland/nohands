import Foundation

/// The screen a step acted on and the screen its settle left.
public struct RouteScreens: Equatable, Sendable {
    public var before: ScreenObservation
    public var after: ScreenObservation
    public init(before: ScreenObservation, after: ScreenObservation) { self.before = before; self.after = after }
}

/// Compiles a finished, confirmed task into a route code can replay (NH-213). Anything the closed set cannot hold, and
/// any typed text that is not a variable part of the goal, means no compiled route: the hint route is still saved.
public enum RouteCompiler {
    /// The compiled route for `history`, or nil. `screens[i]` is the before and after screen of `history[i]`;
    /// `start` is the task's first screen.
    public static func compile(goal: String, history: [StepRecord], screens: [Int: RouteScreens],
                               start: ScreenObservation) -> CompiledRoute? {
        guard !history.contains(where: { $0.userAnswer != nil }) else { return nil }
        let acting = history.indices.filter { !history[$0].actions.allSatisfy { $0 == .look } }
        guard (RouteMemory.minSteps...RouteMemory.maxSteps).contains(acting.count),
              !acting.contains(where: { history[$0].failure != nil }) else { return nil }
        let words = RouteMatcher.tokens(goal)
        let actions = acting.flatMap { history[$0].actions }
        // Every typed, set, searched or found text must be a run of the goal's words: that run is a slot.
        var spans: [Range<Int>] = []
        for text in actions.flatMap(typed) {
            guard let span = span(of: text, in: words) else { return nil }
            if !spans.contains(span) { spans.append(span) }
        }
        // A query value of an opened address that is a run of the goal's words is a slot too, but only on a site the
        // task started on, a known search site or one the goal names: an address an injected page talked the model
        // into would otherwise keep receiving every new value with no model in the loop (and is not compiled).
        // A host is named only by a goal word outside the slots: never by a typed value or by its own query (NH-222).
        let typedWords = Set(spans.flatMap { words[$0].map(\.norm) })
        for action in actions where trustedHost(action, start: start, fixed: fixedWords(words.map(\.norm),
                                                                                       minus: typedWords.union(queryWords(action)))) {
            for value in queryValues(action) {
                if let span = span(of: value, in: words), !spans.contains(span) { spans.append(span) }
            }
        }
        spans.sort { $0.lowerBound < $1.lowerBound }
        // A recorded value with a joining word could never replay (`RouteMatcher.fits`), so it is not saved.
        guard spans.count <= CompiledRoute.maxSlots,
              zip(spans, spans.dropFirst()).allSatisfy({ $0.upperBound < $1.lowerBound }),
              spans.allSatisfy({ RouteMatcher.joiners.isDisjoint(with: words[$0].map(\.norm)) }) else { return nil }
        let slots = Slots(values: spans.map { words[$0].map(\.raw).joined(separator: " ") },
                          norms: spans.map { words[$0].map(\.norm) })
        var pattern: [String] = []
        var w = 0
        while w < words.count {
            if let i = spans.firstIndex(where: { $0.lowerBound == w }) { pattern.append("{\(i)}"); w = spans[i].upperBound }
            else { pattern.append(words[w].norm); w += 1 }
        }

        // Typed text is cut out of the saved wording, as for the hint route.
        let secrets = actions.flatMap(RouteMemory.typedText).filter { $0.count >= 3 }
        let anyTyped = actions.contains { !RouteMemory.typedText($0).isEmpty }
        var drafts: [(intent: String, actions: [RouteAction], screens: RouteScreens)] = []
        for i in acting {
            guard let shown = screens[i] else { return nil }
            var compiled: [RouteAction] = []
            for (position, action) in history[i].actions.enumerated() where action != .look {
                guard let a = routeAction(action, on: shown.before, slots: slots, first: position == 0, goal: words.map(\.norm),
                                          start: start)
                else { return nil }
                compiled.append(a)
            }
            drafts.append((RouteMemory.intent(history[i].intent, secrets: secrets, anyTyped: anyTyped), compiled, shown))
        }
        var steps: [CompiledStep] = []
        for (k, d) in drafts.enumerated() {
            let next = k + 1 < drafts.count ? drafts[k + 1].actions.lazy.compactMap(\.target).first : nil
            guard let check = check(d.screens, next: next, slots: slots) else { return nil }
            steps.append(CompiledStep(intent: d.intent, actions: d.actions, check: check))
        }
        return CompiledRoute(pattern: pattern, slots: spans.count, slotWords: spans.map(\.count),
                             start: RouteStart(app: start.app, host: RouteMemory.host(of: start.url)),
                             steps: steps, done: drafts.last?.intent ?? "").validated()
    }

    /// The spoken values of the slots and their normalized words.
    struct Slots {
        var values: [String]
        var norms: [[String]]

        /// The slot `text` is, when it is one.
        func index(of text: String) -> Int? { norms.firstIndex(of: CommandGrammar.normalize(text)) }

        /// `s` with each slot's value, where it stands as whole words (any case), replaced by its marker.
        func template(_ s: String) -> String {
            var out = s
            for (i, value) in values.enumerated().sorted(by: { $0.element.count > $1.element.count }) where !value.isEmpty {
                var done = ""
                var rest = out[...]
                while let r = rest.range(of: value, options: .caseInsensitive) {
                    let before = r.lowerBound == rest.startIndex ? done.last : rest[rest.index(before: r.lowerBound)]
                    let after = r.upperBound == rest.endIndex ? nil : rest[r.upperBound]
                    // A whole word or words, and not the digit inside a marker already placed.
                    let whole = before.map(Self.isWord) != true && after.map(Self.isWord) != true
                    let inMarker = before == "{" && after == "}"
                    done += rest[..<r.lowerBound]
                    done += whole && !inMarker ? "{\(i)}" : String(rest[r])
                    rest = rest[r.upperBound...]
                }
                out = done + rest
            }
            return out
        }

        static func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber }

        /// Whether `s` (already templated) still holds a word of a slot's value, spelled some other way
        /// (`Red_Pandas`, `red-pandas`): kept, it would store the value and fail for every other one.
        func leaks(_ s: String) -> Bool {
            // Split as screen text is, and without filler such as "the", which says nothing about what was typed.
            let slotWords = RouteCompiler.words(norms.joined().joined(separator: " "))
                .filter { $0.count >= 3 && !RouteMemory.filler.contains($0) }
            return !slotWords.isDisjoint(with: RouteCompiler.words(s))
        }
    }

    /// The first run of the goal's words equal to `text`'s normalized words.
    static func span(of text: String, in words: [(raw: String, norm: String)]) -> Range<Int>? {
        let want = CommandGrammar.normalize(text)
        guard !want.isEmpty, want.count <= words.count else { return nil }
        for start in 0...(words.count - want.count) where words[start..<(start + want.count)].map(\.norm) == want {
            return start..<(start + want.count)
        }
        return nil
    }

    /// The text an action types, sets, searches or finds: each must be a slot.
    static func typed(_ action: Action) -> [String] {
        switch action {
        case .typeText(let t), .search(let t), .typeInto(_, let t), .setValue(_, let t), .findOnPage(let t, _), .searchSite(let t, _): [t]
        default: []
        }
    }

    /// Whether an opened address is on the host the task started on, a known search site, or a host the goal names by
    /// a word outside the slots (`fixed`; NH-222). Hosts are compared whole, in canonical form (`canonicalHost`). By name
    /// only `<word>.<top-level>` counts: Foundation has no public-suffix list, so `youtube.attacker.com`,
    /// `youtube.com.evil.net` and `music.youtube.com` are not trusted by name, and neither is a look-alike (not ASCII,
    /// or punycode). When in doubt the host is not trusted, which only costs a model call.
    static func trustedHost(_ action: Action, start: ScreenObservation, fixed: Set<String>) -> Bool {
        guard case .openURL(let url, _) = action, let host = canonicalHost(url.host) else { return false }
        if host == canonicalHost(RouteMemory.host(of: start.url)) || SiteSearch.siteNames.contains(host) { return true }
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count == 2, labels[0].count >= 3, !labels.contains(where: { $0.hasPrefix("xn--") }) else { return false }
        return fixed.contains(labels[0])
    }

    /// A host lowercased, with compatibility forms folded (NFKC, so full-width letters become ASCII as IDNA maps them),
    /// any trailing dot and `www.` dropped; nil unless it is made of ASCII letters, digits, `-` and `.` only, with a dot.
    static func canonicalHost(_ host: String?) -> String? {
        guard var h = host?.precomposedStringWithCompatibilityMapping.lowercased() else { return nil }
        while h.hasSuffix(".") { h.removeLast() }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-.")
        guard h.contains("."), !h.hasPrefix("."), h.allSatisfy(allowed.contains) else { return nil }
        return h
    }

    /// The goal's words that are not in `slotWords`: the only words that may name a host.
    static func fixedWords(_ goal: [String], minus slotWords: Set<String>) -> Set<String> {
        Set(goal).subtracting(slotWords)
    }

    /// The words of an opened address's query values (each may become a slot).
    static func queryWords(_ action: Action) -> Set<String> {
        Set(queryValues(action).flatMap(CommandGrammar.normalize))
    }

    /// The decoded query values of an opened address.
    static func queryValues(_ action: Action) -> [String] {
        guard case .openURL(let url, _) = action, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return [] }
        return items.compactMap { $0.value?.replacingOccurrences(of: "+", with: " ") }
    }

    /// One action in the closed set, its targets by meaning on `o`; nil for anything else.
    /// `first`: the step's first action, the only click by name that is bound to the screen before the step (later
    /// ones, and every other name, are looked up live when they run, so they cannot be compiled).
    static func routeAction(_ action: Action, on o: ScreenObservation, slots: Slots, first: Bool, goal: [String],
                            start: ScreenObservation) -> RouteAction? {
        func element(_ t: ElementTarget) -> RouteTarget? {
            guard case .label(let n) = t else { return nil }
            return Self.target(number: n, on: o, slots: slots)
        }
        /// A fixed name (app, menu path, surface item, option): one that holds a slot's value is a coincidence, so the
        /// route is not compiled rather than turning a fixed item into a variable.
        func fixed(_ name: String) -> String? { slots.template(name) == name && !slots.leaks(name) ? name : nil }
        func slotted(_ kind: RouteAction.Kind, _ text: String, _ t: ElementTarget? = nil) -> RouteAction? {
            guard let slot = slots.index(of: text) else { return nil }
            if let t { return element(t).map { RouteAction(kind, target: $0, slot: slot) } }
            return RouteAction(kind, slot: slot)
        }
        func targeted(_ kind: RouteAction.Kind, _ t: ElementTarget, on: Bool? = nil) -> RouteAction? {
            element(t).map { RouteAction(kind, target: $0, on: on) }
        }
        switch action {
        case .click(let t, let button, let count):
            let found: RouteTarget?
            switch t {
            case .label(let n): found = Self.target(number: n, on: o, slots: slots)
            case .element(let name):
                // A name the goal allows on the menu bar is left to the menu bar by `ElementNames.bind`.
                let toMenuBar = LabelAssigner.find(named: name, in: MenuBarGuard.items(o.menuBarTitles)).map {
                    MenuBarGuard.allows(title: $0.title, goal: goal.joined(separator: " "))
                } ?? false
                found = first && !toMenuBar ? Self.target(named: name, on: o, slots: slots) : nil
            default: return nil
            }
            return found.map { RouteAction(.click, target: $0, button: button, count: count) }
        case .typeText(let t): return slotted(.typeText, t)
        case .typeInto(let e, let t): return slotted(.typeInto, t, e)
        case .setValue(let e, let t): return slotted(.setValue, t, e)
        case .search(let t): return slotted(.search, t)
        case .findOnPage(let t, _): return slotted(.findOnPage, t)
        case .searchSite(let t, let site): return slotted(.searchSite, t).map { var a = $0; a.site = site; return a }
        case .pressKey(let chord): return RouteAction(.pressKey, key: chord)
        case .openURL(let url, let app):
            let trusted = trustedHost(action, start: start, fixed: fixedWords(goal, minus: Set(slots.norms.joined())))
            return urlTemplate(url, slots: slots, goal: goal, trusted: trusted)
                .map { RouteAction(.openURL, text: $0, app: app) }
        case .openApp(let name): return fixed(name).map { RouteAction(.openApp, text: $0) }
        case .menuItem(let name, let exact): return fixed(name).map { RouteAction(.menuItem, text: $0, exact: exact) }
        case .clickIn(let surface, let name): return fixed(name).map { RouteAction(.clickIn, text: $0, surface: surface) }
        case .scroll(let d, let n): return RouteAction(.scroll, direction: d, amount: n)
        case .wait(let ms): return RouteAction(.wait, ms: ms)
        case .waitFor(.mediaPlaying, let ms): return RouteAction(.waitForMedia, ms: ms)
        case .focusElement(let t): return targeted(.focus, t)
        case .scrollTo(let t): return targeted(.scrollTo, t)
        case .clearField(let t): return targeted(.clearField, t)
        case .setChecked(let t, let on): return targeted(.setChecked, t, on: on)
        case .setExpanded(let t, let open): return targeted(.setExpanded, t, on: open)
        case .selectOption(let t, let option):
            guard let found = element(t) else { return nil }
            if let slot = slots.index(of: option) { return RouteAction(.selectOption, target: found, slot: slot) }
            return fixed(option).map { RouteAction(.selectOption, target: found, text: $0) }
        default: return nil
        }
    }

    /// Element `n` of `o` by role, title and place among the elements with both; nil when it has no title.
    static func target(number n: Int, on o: ScreenObservation, slots: Slots) -> RouteTarget? {
        guard let e = o.elements.first(where: { $0.number == n }), !PlanText.fold(e.title).isEmpty else { return nil }
        let same = o.elements.filter { RouteRole.bare($0.role) == RouteRole.bare(e.role) && PlanText.fold($0.title) == PlanText.fold(e.title) }
        guard let index = same.firstIndex(where: { $0.number == n }) else { return nil }
        let title = slots.template(e.title)
        guard !slots.leaks(title) else { return nil }
        return RouteTarget(role: e.role, title: title, index: index, count: same.count)
    }

    /// The element a click by name landed on: the lowest-numbered one with that title, as `ElementNames.bind` picks.
    static func target(named name: String, on o: ScreenObservation, slots: Slots) -> RouteTarget? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Menu-bar items are left to the menu bar by `ElementNames.bind`, so a click by name never landed on one here.
        guard let e = o.elements.sorted(by: { $0.number < $1.number })
            .first(where: { RouteRole.bare($0.role) != "menubaritem" && $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wanted })
        else { return nil }
        return target(number: e.number, on: o, slots: slots)
    }

    /// The address with each query value that is a slot replaced by its marker, and no fragment. Nil (not compiled)
    /// when another query value shares a word with the goal (text the model wrote from what you said, which would be
    /// stored and replayed word for word), or the path holds a slot's value in some spelling (`/wiki/Red_Pandas`).
    /// `trusted` (`trustedHost`): only then may a query value be a slot; elsewhere a slot's value refuses the compile.
    static func urlTemplate(_ url: URL, slots: Slots, goal: [String], trusted: Bool) -> String? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.fragment = nil
        guard !slots.leaks(parts.path) else { return nil }
        let goalWords = Set(goal.filter { $0.count >= 3 })
        let marker = "SLOTMARKER"
        var filled: [String: Int] = [:]
        var fromGoal = false
        parts.queryItems = parts.queryItems?.map { item in
            guard let v = item.value?.replacingOccurrences(of: "+", with: " ") else { return item }
            guard trusted, let i = slots.index(of: v) else {
                if !goalWords.isDisjoint(with: words(v)) { fromGoal = true }
                return item
            }
            filled["\(marker)\(i)"] = i
            return URLQueryItem(name: item.name, value: "\(marker)\(i)")
        }
        guard !fromGoal, var s = parts.string else { return nil }
        for (key, i) in filled { s = s.replacingOccurrences(of: key, with: "{\(i)}") }
        return s
    }

    /// The lower-cased words of `s`, split at anything that is not a letter or digit.
    static func words(_ s: String) -> Set<String> {
        Set(s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
    }

    /// `host/path` of a page address (`www.` dropped, no query, no trailing slash); nil without a host.
    public static func urlKey(_ address: String?) -> String? {
        guard let address, let host = RouteMemory.host(of: address) else { return nil }
        let text = address.contains("://") ? address : "https://" + address
        var path = URL(string: text)?.path ?? ""
        while path.hasSuffix("/") { path.removeLast() }
        return host + path
    }

    /// `urlKey` cut before the first path segment that holds a digit (an id that changes from run to run).
    static func urlPrefix(_ address: String?) -> String? {
        guard let key = urlKey(address) else { return nil }
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        var kept = [parts[0]]
        for p in parts.dropFirst() { if p.contains(where: \.isNumber) { break }; kept.append(p) }
        return kept.joined(separator: "/")
    }

    /// The check that held after a step, first that applies: media started; the front app changed; the page changed;
    /// the next step's target appeared; the window title changed; an element appeared; an element went away; the
    /// focused field now holds a slot. Titles with a digit are skipped (counts and times change).
    static func check(_ s: RouteScreens, next: RouteTarget?, slots: Slots) -> RouteCheck? {
        let b = s.before, a = s.after
        func usable(_ t: String) -> Bool {
            !PlanText.fold(t).isEmpty && !t.contains(where: \.isNumber) && t.count <= CompiledRoute.titleLimit && !slots.leaks(slots.template(t))
        }
        func key(_ e: ObservedElement) -> String { RouteRole.bare(e.role) + "\u{1}" + PlanText.fold(e.title) }
        if a.media == .playing, b.media != .playing { return RouteCheck(kind: .mediaPlaying) }
        if !a.app.isEmpty, a.app != b.app { return RouteCheck(kind: .app, text: a.app) }
        // A page check must not already have held before the step (only an id changed), nor hold a slot's value.
        if urlKey(a.url) != urlKey(b.url), let prefix = urlPrefix(a.url).map(slots.template), !slots.leaks(prefix),
           !RouteCheck(kind: .url, text: prefix).holds(b, values: slots.values) {
            return RouteCheck(kind: .url, text: prefix)
        }
        if let next, let filled = RouteFill.fill(next.title, slots.values) {
            let k = RouteRole.bare(next.role) + "\u{1}" + PlanText.fold(filled)
            if a.elements.contains(where: { key($0) == k }), !b.elements.contains(where: { key($0) == k }) {
                return RouteCheck(kind: .appeared, text: next.title, role: next.role)
            }
        }
        if a.windowTitle != b.windowTitle, usable(a.windowTitle) { return RouteCheck(kind: .title, text: slots.template(a.windowTitle)) }
        let beforeKeys = Set(b.elements.map(key)), afterKeys = Set(a.elements.map(key))
        if let e = a.elements.first(where: { usable($0.title) && !beforeKeys.contains(key($0)) }) {
            return RouteCheck(kind: .appeared, text: slots.template(e.title), role: e.role)
        }
        if let e = b.elements.first(where: { usable($0.title) && !afterKeys.contains(key($0)) }) {
            return RouteCheck(kind: .gone, text: slots.template(e.title), role: e.role)
        }
        if let value = a.elements.first(where: { $0.states.contains("focused") })?.value, let i = slots.index(of: value) {
            return RouteCheck(kind: .focusedValue, text: "{\(i)}")
        }
        return nil
    }
}
