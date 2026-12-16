import Foundation

/// `scripts/short-task-eval.json` (`kind: "short-task"`): realistic menu trees per app, and cases that say a request,
/// the app, what is on screen and the accepted choice at each step, or that nothing fits.
public struct ShortTaskFixture: Sendable, Decodable {
    /// Each app's menu items in menu bar order as "File > Export To > PDF…"; a leading "-" marks a disabled item. The
    /// submenus on the way ("File > Export To") are added as submenu entries.
    public var apps: [String: [MenuEntry]]
    public var cases: [ShortTaskCase]

    private enum CodingKeys: String, CodingKey { case apps, cases }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apps = try c.decode([String: [String]].self, forKey: .apps).mapValues(Self.entries)
        cases = try c.decode([ShortTaskCase].self, forKey: .cases)
        for t in cases where apps[t.app] == nil {
            throw DecodingError.dataCorruptedError(forKey: .cases, in: c, debugDescription: "no menus for app \(t.app)")
        }
    }

    static func entries(_ lines: [String]) -> [MenuEntry] {
        var out: [MenuEntry] = [], seen = Set<String>()
        for line in lines {
            let enabled = !line.hasPrefix("-")
            let parts = (enabled ? line : String(line.dropFirst())).components(separatedBy: " > ").map { $0.trimmingCharacters(in: .whitespaces) }
            for depth in 1..<max(1, parts.count - 1) where seen.insert(parts.prefix(depth + 1).joined(separator: ">")).inserted {
                out.append(MenuEntry(title: parts[depth], path: Array(parts.prefix(depth)), enabled: true, hasSubmenu: true))
            }
            out.append(MenuEntry(title: parts.last!, path: Array(parts.dropLast()), enabled: enabled))
        }
        return out
    }
}

/// One control on a fixture screen.
public struct ShortTaskElement: Sendable, Decodable {
    public var role: String
    public var title: String
    public var value: String?
    public var states: [String]?
}

/// One step of a case: the screen it chooses in (step 1: the app's window; later: what the last step opened) and the
/// accepted answers: a menu path or control title, or "done".
public struct ShortTaskStepExpect: Sendable, Decodable {
    public var surface: String?
    public var elements: [ShortTaskElement]?
    public var accept: [String]
    /// For a text field or checkbox choice: the value it must carry (compared loosely).
    public var value: String?
}

public struct ShortTaskCase: Sendable, Decodable {
    public var say: String
    public var app: String
    public var elements: [ShortTaskElement]?
    /// Empty when the case expects not supported.
    public var steps: [ShortTaskStepExpect]
    public var tags: [String]

    private enum CodingKeys: String, CodingKey { case say, app, elements, steps, expect, tags }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        say = try c.decode(String.self, forKey: .say)
        app = try c.decode(String.self, forKey: .app)
        elements = try c.decodeIfPresent([ShortTaskElement].self, forKey: .elements)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        let expect = try c.decodeIfPresent(String.self, forKey: .expect)
        steps = try c.decodeIfPresent([ShortTaskStepExpect].self, forKey: .steps) ?? []
        guard (expect == "not_supported") == steps.isEmpty, steps.count <= ShortTaskLoop.maxSteps else {
            throw DecodingError.dataCorruptedError(forKey: .steps, in: c, debugDescription: "\(say): steps, or expect not_supported")
        }
    }

    public var expectsNotSupported: Bool { steps.isEmpty }

    static func observed(_ elements: [ShortTaskElement]?) -> [ObservedElement] {
        (elements ?? []).enumerated().map {
            ObservedElement(number: $0.offset + 1, role: $0.element.role, title: $0.element.title, value: $0.element.value,
                            states: $0.element.states ?? [])
        }
    }

    /// The candidates the code offers at step `k` (0-based), as the app would: the first from the menus and window,
    /// later ones from what the previous step opened.
    public func candidates(step k: Int, menus: [MenuEntry]) -> [ShortTaskCandidate] {
        if k == 0 { return ShortTaskCandidates.rank(request: say, menus: menus, elements: Self.observed(elements)) }
        return ShortTaskCandidates.opened(request: say, elements: Self.observed(steps[k].elements))
    }

    /// What "Done so far" says before step `k`, taking the expected choices as done (the eval scores each step alone).
    public func done(before k: Int) -> [String] {
        (0..<k).map { i in
            let opened = steps[i + 1].surface == (i == 0 ? nil : steps[i].surface) ? nil : steps[i + 1].surface
            return steps[i].accept[0] + (steps[i].value.map { " set to \"\($0)\"" } ?? "") + (opened.map { " (\($0) opened)" } ?? "")
        }
    }

    public func prompt(step k: Int, menus: [MenuEntry]) -> ModelPrompt {
        ShortTaskPrompt.prompt(request: say, app: app, done: done(before: k), candidates: candidates(step: k, menus: menus))
    }

    /// Nil when `answer` at step `k` is accepted, else why not.
    public func problem(_ answer: ShortTaskAnswer, step k: Int, candidates: [ShortTaskCandidate]) -> String? {
        guard !expectsNotSupported else {
            if case .none = answer { return nil }
            return "expected not_supported"
        }
        let want = steps[k]
        switch answer {
        case .done: return want.accept.contains("done") ? nil : "said done"
        case .none(let reason): return "said none (\(reason))"
        case .pick(let n, let value):
            let got = candidates[n - 1]
            guard want.accept.contains(where: { RouterEval.normalize($0) == RouterEval.normalize(got.name) }) else {
                return "picked \(got.name)"
            }
            if let v = want.value, !(value.map { RouterEval.normalize($0) == RouterEval.normalize(v) } ?? false) {
                return "value \(value ?? "none"), wanted \(v)"
            }
            return nil
        }
    }
}
