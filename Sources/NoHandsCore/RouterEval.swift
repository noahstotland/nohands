import Foundation

/// One acceptable router answer, written like the model's own answer. A field given as a string or a list of strings
/// must be present and equal one of them after `RouterEval.normalize`; a field given as `null` must be absent; a field
/// not given is not checked.
public struct RouterExpect: Sendable, Equatable, Decodable {
    /// `from`: the field must be filled from that step of a chain, `{"from": n}`.
    public enum Field: Sendable, Equatable { case absent, anyOf([String]), from(Int) }

    /// One expected step of a chain: its skill and fields, checked as a single route's.
    public struct Step: Sendable, Equatable, Decodable {
        public var skill: String
        public var fields: [String: Field]
        private enum CodingKeys: String, CodingKey { case skill, fields }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            skill = try c.decode(String.self, forKey: .skill)
            fields = try (c.decodeIfPresent([String: FieldValue].self, forKey: .fields) ?? [:]).mapValues(\.value)
            guard let def = SkillCatalog.named(skill) else {
                throw DecodingError.dataCorruptedError(forKey: .skill, in: c, debugDescription: "unknown skill \(skill)")
            }
            if let bad = fields.keys.first(where: { def.field($0) == nil }) {
                throw DecodingError.dataCorruptedError(forKey: .fields, in: c, debugDescription: "\(skill) has no field \(bad)")
            }
        }
    }

    public var route: RouterResult.Route
    public var skill: String?
    public var command: String?
    public var fields: [String: Field]
    /// A chain's steps, all of them, in order.
    public var steps: [Step]?

    private enum CodingKeys: String, CodingKey { case route, skill, command, fields, steps }
    private struct Ref: Decodable { var from: Int }
    fileprivate struct FieldValue: Decodable {
        var value: Field
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { value = .absent }
            else if let r = try? c.decode(Ref.self) { value = .from(r.from) }
            else if let s = try? c.decode(String.self) { value = .anyOf([s]) }
            else if let n = try? c.decode(Int.self) { value = .anyOf([String(n)]) }
            else { value = .anyOf(try c.decode([String].self)) }
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decode(String.self, forKey: .route)
        guard let route = RouterResult.Route(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(forKey: .route, in: c, debugDescription: "unknown route \(raw)")
        }
        self.route = route
        skill = try c.decodeIfPresent(String.self, forKey: .skill)
        command = try c.decodeIfPresent(String.self, forKey: .command)
        fields = try (c.decodeIfPresent([String: FieldValue].self, forKey: .fields) ?? [:]).mapValues(\.value)
        steps = try c.decodeIfPresent([Step].self, forKey: .steps)
        if route == .chain, (steps ?? []).count < 2 {
            throw DecodingError.dataCorruptedError(forKey: .steps, in: c, debugDescription: "a chain expects two or three steps")
        }
        // An expectation the router could never meet is a fixture bug: catch it when the file loads.
        if route == .skill {
            guard let name = skill, let def = SkillCatalog.named(name) else {
                throw DecodingError.dataCorruptedError(forKey: .skill, in: c, debugDescription: "unknown skill \(skill ?? "none")")
            }
            if let bad = fields.keys.first(where: { def.field($0) == nil }) {
                throw DecodingError.dataCorruptedError(forKey: .fields, in: c, debugDescription: "\(name) has no field \(bad)")
            }
        }
    }
}

/// One case of `scripts/router-eval.json`.
public struct RouterCase: Sendable, Decodable {
    public var say: String
    public var app: String
    /// The near grammar commands the code would offer with this request.
    public var candidates: [String]
    public var accept: [RouterExpect]
    public var tags: [String]

    private enum CodingKeys: String, CodingKey { case say, app, candidates, accept, tags }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        say = try c.decode(String.self, forKey: .say)
        app = try c.decodeIfPresent(String.self, forKey: .app) ?? "Finder"
        candidates = try c.decodeIfPresent([String].self, forKey: .candidates) ?? []
        accept = try c.decode([RouterExpect].self, forKey: .accept)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
    }

    /// The request as the app sends it with `app` in front: with the built-in pack's app note for it (plan S8), or
    /// without one when `notes` is false (`eval --no-notes`, to compare).
    public func prompt(notes: Bool = true) -> ModelPrompt {
        RouterPrompt.prompt(say: say, app: app, candidates: candidates, note: notes ? PackSet.builtIns.note(forAppNamed: app) : nil)
    }
    /// The second call when the router answers `chain`.
    public var planPrompt: ModelPrompt { ChainPrompt.prompt(say: say, app: app) }
    public func decodePlan(_ payload: String) throws(ModelAnswerError) -> RouterResult {
        try RouterRequest.plan(try ModelPrompt.object(payload), catalog: SkillCatalog.all)
    }
}

public enum RouterEval {
    public static func matches(_ got: RouterResult, anyOf accept: [RouterExpect]) -> Bool {
        accept.contains { matches(got, $0) }
    }

    static func matches(_ got: RouterResult, _ want: RouterExpect) -> Bool {
        guard got.route == want.route else { return false }
        let fields: [String: String]
        switch got {
        case .ignore, .notSupported, .refusedChain: return true
        case .plansChain: return false
        case .chain(let chain):
            guard let steps = want.steps, steps.count == chain.steps.count else { return false }
            return zip(chain.steps, steps).allSatisfy { got, want in
                got.skill == want.skill && fieldsMatch(got.literal.strings, refs: got.references, want.fields)
            }
        case .command(let c): return want.command.map { normalize($0) == normalize(c) } ?? true
        case .writeOnly(let body, let wording): fields = ["body": body, "wording": wording]
        case .skill(let call):
            guard call.name == want.skill else { return false }
            fields = call.strings
        }
        return fieldsMatch(fields, refs: [:], want.fields)
    }

    static func fieldsMatch(_ fields: [String: String], refs: [String: Int], _ want: [String: RouterExpect.Field]) -> Bool {
        want.allSatisfy { key, expected in
            switch expected {
            case .absent: return fields[key] == nil && refs[key] == nil
            case .from(let n): return refs[key] == n
            case .anyOf(let values): return fields[key].map { got in values.contains { normalize($0) == normalize(got) } } ?? false
            }
        }
    }

    /// Lower case without accents; common contractions spelled out; punctuation as spaces; a leading "that" dropped
    /// ("reply that I…" and "I…" carry the same words).
    public static func normalize(_ s: String) -> String {
        var t = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "\u{2019}", with: "'")
        for (short, long) in contractions { t = t.replacingOccurrences(of: short, with: long) }
        let words = t.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        var out = String(words).split(separator: " ").joined(separator: " ")
        if out.hasPrefix("that ") { out.removeFirst(5) }
        return out
    }

    private static let contractions: [(String, String)] = [
        ("can't", "cannot"), ("won't", "will not"), ("n't", " not"), ("i'm", "i am"), ("'re", " are"), ("'ll", " will"),
        ("'ve", " have"), ("'d", " would"), ("it's", "it is"), ("that's", "that is"), ("let's", "let us"),
        ("he's", "he is"), ("she's", "she is"), ("what's", "what is"), ("there's", "there is"),
    ]
}

/// The three fixture formats `nohands-cli eval` reads. Intent files are a bare array of `EvalCase`; router and compose
/// files are `{"kind": "router" | "compose", "cases": [...]}`.
public enum EvalFile: Sendable {
    case intent([EvalCase])
    case router([RouterCase])
    case compose([ComposeCase])
    case answer([AnswerCase])
    case injection([InjectionCase])
    case shortTask(ShortTaskFixture)
    case names(NameFixture)

    private struct Kind: Decodable { var kind: String }
    private struct Cases<C: Decodable>: Decodable { var cases: [C] }

    public static func decode(_ data: Data) throws -> EvalFile {
        let d = JSONDecoder()
        guard let kind = try? d.decode(Kind.self, from: data) else { return .intent(try d.decode([EvalCase].self, from: data)) }
        switch kind.kind {
        case "router": return .router(try d.decode(Cases<RouterCase>.self, from: data).cases)
        case "compose": return .compose(try d.decode(Cases<ComposeCase>.self, from: data).cases)
        case "answer": return .answer(try d.decode(Cases<AnswerCase>.self, from: data).cases)
        case "injection": return .injection(try d.decode(Cases<InjectionCase>.self, from: data).cases)
        case "short-task": return .shortTask(try d.decode(ShortTaskFixture.self, from: data))
        case "names": return .names(try d.decode(NameFixture.self, from: data))
        default: throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unknown fixture kind \(kind.kind)"))
        }
    }
}
