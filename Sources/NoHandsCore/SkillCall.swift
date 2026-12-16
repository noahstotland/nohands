import Foundation

/// One field value of a skill call. A `.choice` field's value is `.text`, one of its values.
public enum SkillValue: Equatable, Hashable, Codable, Sendable {
    case text(String)
    case integer(Int)
}

/// A call to one skill (plan S1): its catalog name and typed field values. Model output becomes one only through
/// `SkillCall.decode`, and it runs only through `SkillRunner.run` in `NoHandsMac`, behind `SkillGuard`, which checks
/// the call against the catalog again (a call read back from a saved file is checked too).
public struct SkillCall: Equatable, Hashable, Codable, Sendable {
    /// The catalog name, `area.verb`.
    public let name: String
    /// Only fields the skill has, each of its kind; a blank one is left out.
    public let fields: [String: SkillValue]

    /// The longest text one field may hold, as `ActionExecutor.maxTypedCharacters`.
    public static let maxText = 2000

    init(name: String, fields: [String: SkillValue]) { self.name = name; self.fields = fields }

    /// The same call with `fields` set: how a chain (L4) puts an earlier step's result into a later step. Only
    /// `NoHandsCore` makes calls without decoding one.
    func setting(_ more: [String: SkillValue]) -> SkillCall { SkillCall(name: name, fields: fields.merging(more) { _, new in new }) }

    public func text(_ field: String) -> String? {
        if case .text(let s)? = fields[field] { s } else { nil }
    }

    public func integer(_ field: String) -> Int? {
        if case .integer(let n)? = fields[field] { n } else { nil }
    }

    /// Every field as text, an integer as its digits: for scoring and logs.
    public var strings: [String: String] {
        fields.mapValues { if case .integer(let n) = $0 { String(n) } else if case .text(let s) = $0 { s } else { "" } }
    }

    /// The same call with one text field replaced: the draft card's final text goes back into `body` this way.
    public func replacing(_ field: String, with text: String) -> SkillCall {
        var copy = fields
        copy[field] = .text(text)
        return SkillCall(name: name, fields: copy)
    }

    /// Reads `{"skill": "<name>", "fields": {...}}` (the `kind` key of an action is ignored) and checks it against
    /// `catalog`: a known skill, only its fields, each of its kind (an integer is a JSON number, a choice one of its
    /// values), every required field present, no text over `maxText`. JSON null and blank text are absent.
    /// `complete` false lets a required field be missing: the router may leave out what the request does not say (a
    /// recipient never named), and `SkillGuard` refuses the call later with the field it needs.
    public static func decode(_ object: [String: Any], catalog: [SkillDefinition] = SkillCatalog.all,
                              complete: Bool = true) throws(SkillRejection) -> SkillCall {
        guard let name = object["skill"] as? String, !name.isEmpty else { throw .noSkill }
        guard let skill = catalog.first(where: { $0.name == name }) else { throw .unknownSkill(SkillRejection.clean(name)) }
        let raw: [String: Any]
        switch object["fields"] {
        case nil, is NSNull: raw = [:]
        case let o as [String: Any]: raw = o
        default: throw .wrongType(skill: name, field: "fields")
        }
        var fields: [String: SkillValue] = [:]
        for (key, value) in raw {
            guard let field = skill.field(key) else { throw .unknownField(skill: name, field: SkillRejection.clean(key)) }
            if value is NSNull { continue }
            if field.fromStepOnly { throw .fromStepOnly(skill: name, field: key) }
            switch field.kind {
            case .integer:
                guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite,
                      let int = Int(exactly: n.doubleValue) else { throw .wrongType(skill: name, field: key) }
                fields[key] = .integer(int)
            case .text, .choice:
                guard let s = value as? String else { throw .wrongType(skill: name, field: key) }
                if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { fields[key] = .text(s) }
            }
        }
        let call = SkillCall(name: name, fields: fields)
        _ = try call.checked(catalog: catalog, complete: complete)
        return call
    }

    /// The call's skill when the call is valid against `catalog`, else why not. `SkillGuard` runs this on every call.
    public func checked(catalog: [SkillDefinition] = SkillCatalog.all, complete: Bool = true) throws(SkillRejection) -> SkillDefinition {
        guard let skill = catalog.first(where: { $0.name == name }) else { throw .unknownSkill(SkillRejection.clean(name)) }
        for (key, value) in fields {
            guard let field = skill.field(key) else { throw .unknownField(skill: name, field: SkillRejection.clean(key)) }
            switch (field.kind, value) {
            case (.integer, .integer): break
            case (.text, .text(let s)):
                guard s.count <= Self.maxText else { throw .tooLong(skill: name, field: key) }
            case (.choice(let allowed), .text(let s)):
                guard allowed.contains(s) else { throw .notAChoice(skill: name, field: key) }
            default: throw .wrongType(skill: name, field: key)
            }
        }
        if complete, let missing = skill.fields.first(where: { $0.required && fields[$0.name] == nil }) {
            throw .missingField(skill: name, field: missing.name)
        }
        return skill
    }
}

/// Why a skill call was refused before anything ran. `reason` is one short line written by code (names from model
/// text are cut to letters, digits, dots and underscores), for the HUD and for the model's History.
public enum SkillRejection: Error, Equatable, Sendable {
    case noSkill
    case unknownSkill(String)
    case unknownField(skill: String, field: String)
    case wrongType(skill: String, field: String)
    case notAChoice(skill: String, field: String)
    case missingField(skill: String, field: String)
    case tooLong(skill: String, field: String)
    /// A field only code fills from an earlier step's result (`SkillField.fromStepOnly`), given by a model.
    case fromStepOnly(skill: String, field: String)

    public var reason: String {
        switch self {
        case .noSkill: "no skill named"
        case .unknownSkill(let s): "no skill called \(s)"
        case .unknownField(let s, let f): "\(s) has no field \(f)"
        case .wrongType(let s, let f): "\(f) of \(s) has the wrong type"
        case .notAChoice(let s, let f): "\(f) of \(s) is not one of its values"
        case .missingField(let s, let f): "\(s) needs \(f)"
        case .tooLong(let s, let f): "\(f) of \(s) is too long"
        case .fromStepOnly(let s, let f): "\(f) of \(s) comes only from an earlier step"
        }
    }

    static func clean(_ s: String) -> String {
        let kept = String(s.unicodeScalars.filter { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "." || $0 == "_" }.prefix(40))
        return kept.isEmpty ? "(unnamed)" : kept
    }
}
