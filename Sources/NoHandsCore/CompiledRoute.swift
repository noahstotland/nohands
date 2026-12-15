import Foundation

/// An element a replayed step acts on, found again by meaning (NH-213): its role, its title, and its place among the
/// elements on that screen with the same role and title. Never a label number or a screen position.
public struct RouteTarget: Codable, Equatable, Sendable {
    public var role: String
    /// May hold slot markers (`{0}`), filled with the spoken values before matching.
    public var title: String
    public var index: Int
    /// How many elements had this role and title when the task was recorded; a replay needs the same count.
    public var count: Int
    public init(role: String, title: String, index: Int = 0, count: Int = 1) {
        self.role = role; self.title = title; self.index = index; self.count = count
    }
}

/// What the screen showed after a recorded step, checked after the same step replays.
public struct RouteCheck: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// The front app is `text`.
        case app
        /// The page's host and path are `text` or start with `text/`.
        case url
        /// The window title contains `text`.
        case title
        /// An element with `role` and title `text` is (or is not) on screen.
        case appeared, gone
        /// The focused field's value contains `text`, which is only ever a slot.
        case focusedValue
        case mediaPlaying
    }
    public var kind: Kind
    public var text: String
    public var role: String?
    public init(kind: Kind, text: String = "", role: String? = nil) { self.kind = kind; self.text = text; self.role = role }
}

/// One action of a compiled step. A closed set: anything else is never compiled. An action that types, sets, searches
/// or finds text holds only `slot`, the index of a variable part of the goal, never the text.
public struct RouteAction: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case click, typeText, typeInto, setValue, pressKey, openURL, openApp, search, searchSite, findOnPage, menuItem
        case scroll, wait, waitForMedia, focus, setChecked, setExpanded, scrollTo, clearField, selectOption, clickIn
    }
    public var kind: Kind
    public var target: RouteTarget?
    public var slot: Int?
    /// A name (app, menu path, surface item, option) or, for `openURL`, the address; may hold slot markers.
    public var text: String?
    public var key: KeyChord?
    public var button: MouseButton?
    public var count: Int?
    public var direction: Direction?
    public var amount: Int?
    public var ms: Int?
    public var site: String?
    public var app: String?
    public var surface: DesktopSurface?
    public var exact: Bool?
    public var on: Bool?

    public init(_ kind: Kind, target: RouteTarget? = nil, slot: Int? = nil, text: String? = nil, key: KeyChord? = nil,
                button: MouseButton? = nil, count: Int? = nil, direction: Direction? = nil, amount: Int? = nil,
                ms: Int? = nil, site: String? = nil, app: String? = nil, surface: DesktopSurface? = nil,
                exact: Bool? = nil, on: Bool? = nil) {
        self.kind = kind; self.target = target; self.slot = slot; self.text = text; self.key = key; self.button = button
        self.count = count; self.direction = direction; self.amount = amount; self.ms = ms; self.site = site
        self.app = app; self.surface = surface; self.exact = exact; self.on = on
    }
}

public struct CompiledStep: Codable, Equatable, Sendable {
    public var intent: String
    public var actions: [RouteAction]
    public var check: RouteCheck
    public init(intent: String, actions: [RouteAction], check: RouteCheck) {
        self.intent = intent; self.actions = actions; self.check = check
    }
}

/// Where a recorded task started: the front app, and the page's host when it was on one.
public struct RouteStart: Codable, Equatable, Sendable {
    public var app: String
    public var host: String?
    public init(app: String, host: String? = nil) { self.app = app; self.host = host }
}

/// A finished, confirmed task compiled so code can run it again without the model (NH-213).
public struct CompiledRoute: Codable, Equatable, Sendable {
    /// The goal's normalized words with each variable part as `{i}`.
    public var pattern: [String]
    public var slots: Int
    /// How many words each slot had when the task was recorded; a spoken value may have at most `extraWords` more.
    public var slotWords: [Int]
    public var start: RouteStart
    public var steps: [CompiledStep]
    /// The finish line when every step replayed.
    public var done: String
    /// Failed replays in a row; the second drops the route.
    public var failures: Int
    public init(pattern: [String], slots: Int, slotWords: [Int]? = nil, start: RouteStart, steps: [CompiledStep], done: String,
                failures: Int = 0) {
        self.pattern = pattern; self.slots = slots; self.slotWords = slotWords ?? Array(repeating: 1, count: slots)
        self.start = start; self.steps = steps; self.done = done
        self.failures = failures
    }

    static let maxSlots = 4
    /// Words of the goal that are not slots: at least this many, so a slot never stands for most of a request.
    static let minLiterals = 2
    static let maxSlotWords = 8
    /// How many more words a spoken value may have than the recorded one.
    public static let extraWords = 2
    static let maxWords = 40
    static let wordLimit = 40
    static let maxActions = 8
    static let titleLimit = 120
    static let nameLimit = 120
    static let urlLimit = 400
    static let roleLimit = 40
    static let maxCount = 50
    /// The same ceiling the decoder puts on a model's `wait`.
    static let maxWaitMs = 5_000
    static let maxMediaWaitMs = 30_000
    static let maxScroll = 50

    /// The route as it may be used, or nil. The file is untrusted: every field is checked against its kind, strings are
    /// cut to their limits, and an action keeps only its kind's fields.
    public func validated() -> CompiledRoute? {
        guard (1...Self.maxWords).contains(pattern.count),
              (0...Self.maxSlots).contains(slots), (1...RouteMemory.maxSteps).contains(steps.count),
              (0..<RouteReplay.maxFailures).contains(failures) else { return nil }
        var seen: [Int] = []
        var lastWasSlot = false
        for word in pattern {
            if let n = Self.slotWord(word) {
                guard !lastWasSlot else { return nil }
                seen.append(n)
                lastWasSlot = true
            } else {
                guard !word.isEmpty, word.count <= Self.wordLimit, !word.contains("{"), !word.contains("}"),
                      !word.contains(where: \.isWhitespace) else { return nil }
                lastWasSlot = false
            }
        }
        guard seen.sorted() == Array(0..<slots), pattern.count - seen.count >= Self.minLiterals,
              slotWords.count == slots, slotWords.allSatisfy({ (1...Self.maxSlotWords).contains($0) }) else { return nil }
        let app = ClaudeRequestBuilder.sanitize(start.app, limit: 60)
        guard !app.isEmpty else { return nil }
        var out: [CompiledStep] = []
        for step in steps {
            guard (1...Self.maxActions).contains(step.actions.count) else { return nil }
            var actions: [RouteAction] = []
            for a in step.actions {
                guard let v = validated(a) else { return nil }
                actions.append(v)
            }
            guard let check = validated(step.check) else { return nil }
            out.append(CompiledStep(intent: ClaudeRequestBuilder.sanitize(step.intent, limit: RouteMemory.intentLimit),
                                    actions: actions, check: check))
        }
        return CompiledRoute(pattern: pattern, slots: slots, slotWords: slotWords, start: RouteStart(app: app, host: start.host.flatMap { RouteMemory.host(of: $0) }),
                             steps: out, done: ClaudeRequestBuilder.sanitize(done, limit: RouteMemory.intentLimit), failures: failures)
    }

    /// `{i}` as a pattern word: its index.
    static func slotWord(_ word: String) -> Int? {
        guard word.count == 3, word.first == "{", word.last == "}", let c = word.dropFirst().first, c.isASCII, let d = c.wholeNumberValue else { return nil }
        return d
    }

    /// A string field: cut to `limit`, not empty, and every slot marker in range.
    private func text(_ s: String?, limit: Int) -> String? {
        guard let s else { return nil }
        let t = ClaudeRequestBuilder.sanitize(s, limit: limit)
        guard !t.isEmpty, RouteFill.markers(in: t).allSatisfy({ $0 < slots }) else { return nil }
        return t
    }

    private func validated(_ t: RouteTarget?) -> RouteTarget? {
        guard let t, let role = text(t.role, limit: Self.roleLimit), let title = text(t.title, limit: Self.titleLimit),
              t.index >= 0, t.index < t.count, t.count <= Self.maxCount else { return nil }
        return RouteTarget(role: role, title: title, index: t.index, count: t.count)
    }

    private func validated(_ c: RouteCheck) -> RouteCheck? {
        switch c.kind {
        case .mediaPlaying: return RouteCheck(kind: .mediaPlaying)
        case .appeared, .gone:
            guard let t = text(c.text, limit: Self.titleLimit), let r = text(c.role, limit: Self.roleLimit) else { return nil }
            return RouteCheck(kind: c.kind, text: t, role: r)
        case .focusedValue:
            guard let t = text(c.text, limit: Self.titleLimit), !RouteFill.markers(in: t).isEmpty else { return nil }
            return RouteCheck(kind: c.kind, text: t)
        case .app, .url, .title:
            guard let t = text(c.text, limit: c.kind == .url ? Self.urlLimit : Self.titleLimit) else { return nil }
            return RouteCheck(kind: c.kind, text: t)
        }
    }

    private func validated(_ a: RouteAction) -> RouteAction? {
        let slot = a.slot.flatMap { (0..<slots).contains($0) ? $0 : nil }
        func targeted(_ kind: RouteAction.Kind) -> RouteAction? { validated(a.target).map { RouteAction(kind, target: $0) } }
        switch a.kind {
        case .click:
            let count = a.count ?? 1
            guard let t = validated(a.target), (1...3).contains(count) else { return nil }
            return RouteAction(.click, target: t, button: a.button ?? .left, count: count)
        case .typeText, .search, .findOnPage:
            return slot.map { RouteAction(a.kind, slot: $0) }
        case .typeInto, .setValue:
            guard let t = validated(a.target), let slot else { return nil }
            return RouteAction(a.kind, target: t, slot: slot)
        case .searchSite:
            guard let slot, let site = a.site, SiteSearch.siteNames.contains(site) else { return nil }
            return RouteAction(.searchSite, slot: slot, site: site)
        case .pressKey:
            return a.key.map { RouteAction(.pressKey, key: $0) }
        case .openURL:
            // A spoken value may only ever fill a query value: never the host or the path, and there is no fragment.
            guard let t = text(a.text, limit: Self.urlLimit), RouteFill.url(t, Array(repeating: "x", count: slots)) != nil,
                  !t.contains("#"), RouteFill.markers(in: String(t.prefix { $0 != "?" })).isEmpty else { return nil }
            return RouteAction(.openURL, text: t, app: a.app.flatMap { text($0, limit: 60) })
        case .openApp, .menuItem:
            return text(a.text, limit: Self.nameLimit).map { RouteAction(a.kind, text: $0, exact: a.kind == .menuItem ? a.exact ?? false : nil) }
        case .clickIn:
            guard let surface = a.surface, let t = text(a.text, limit: Self.nameLimit) else { return nil }
            return RouteAction(.clickIn, text: t, surface: surface)
        case .scroll:
            guard let d = a.direction, let n = a.amount, (1...Self.maxScroll).contains(n) else { return nil }
            return RouteAction(.scroll, direction: d, amount: n)
        case .wait:
            guard let ms = a.ms, (0...Self.maxWaitMs).contains(ms) else { return nil }
            return RouteAction(.wait, ms: ms)
        case .waitForMedia:
            guard let ms = a.ms, (0...Self.maxMediaWaitMs).contains(ms) else { return nil }
            return RouteAction(.waitForMedia, ms: ms)
        case .focus, .scrollTo, .clearField: return targeted(a.kind)
        case .setChecked:
            guard let t = validated(a.target) else { return nil }
            return RouteAction(.setChecked, target: t, on: a.on)
        case .setExpanded:
            guard let t = validated(a.target), let on = a.on else { return nil }
            return RouteAction(.setExpanded, target: t, on: on)
        case .selectOption:
            guard let t = validated(a.target) else { return nil }
            if let slot { return RouteAction(.selectOption, target: t, slot: slot) }
            return text(a.text, limit: Self.nameLimit).map { RouteAction(.selectOption, target: t, text: $0) }
        }
    }
}

/// Slot markers (`{0}` to `{9}`) in route strings, and filling them with the spoken values.
public enum RouteFill {
    /// The indices of the markers in `s`, in order.
    public static func markers(in s: String) -> [Int] {
        var out: [Int] = []
        let c = Array(s)
        var i = 0
        while i + 2 < c.count {
            if c[i] == "{", c[i + 1].isASCII, let d = c[i + 1].wholeNumberValue, c[i + 2] == "}" { out.append(d); i += 3 } else { i += 1 }
        }
        return out
    }

    /// `s` with each marker replaced by its value (percent-encoded when `encode`); nil when a marker has no value.
    public static func fill(_ s: String, _ values: [String], encode: Bool = false) -> String? {
        var out = ""
        let c = Array(s)
        var i = 0
        while i < c.count {
            if i + 2 < c.count, c[i] == "{", c[i + 1].isASCII, let d = c[i + 1].wholeNumberValue, c[i + 2] == "}" {
                guard d < values.count else { return nil }
                out += encode ? (values[d].addingPercentEncoding(withAllowedCharacters: urlValue) ?? "") : values[d]
                i += 3
            } else {
                out.append(c[i])
                i += 1
            }
        }
        return out
    }

    /// The address an `openURL` template makes with these values: `http` or `https` with a host, or nil.
    public static func url(_ template: String, _ values: [String]) -> URL? {
        guard let s = fill(template, values, encode: true), let url = URL(string: s),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else { return nil }
        return url
    }

    /// What a value may hold unescaped in a query value or a path segment.
    private static let urlValue: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=+?#/")
        return set
    }()
}
