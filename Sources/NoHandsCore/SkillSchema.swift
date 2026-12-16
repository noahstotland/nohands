import Foundation

/// JSON schemas generated from the skill catalog, one per skill, so a constrained answer can only hold the fields that
/// skill has (M4: 22 of 45 local router misses were a field the skill lacks, allowed by the one flat schema).
///
/// - Ollama: `call(skill)` is a `format` for one known skill; `anyOfCalls(skills)` lets the model pick the skill and
///   binds the fields to it (Ollama turns `anyOf` into a grammar; `skill` comes before `fields`, so the choice is made
///   first). L2 adds its other routes as more `anyOf` branches.
/// - Claude: `claudeTool(skill)` is one tool definition; `skill(forToolName:)` maps a `tool_use` name back.
/// Either way the answer still goes through `SkillCall.decode`.
public enum SkillSchema {
    /// The `fields` object of one skill: its properties in catalog order, required ones listed (unless `required` is
    /// false: the router may leave out what the request does not say), nothing else allowed.
    public static func fields(_ skill: SkillDefinition, required: Bool = true) -> OrderedJSON {
        let properties: [(String, OrderedJSON)] = skill.fields.map { f in
            var p: [(String, OrderedJSON)]
            switch f.kind {
            case .text: p = [("type", .string("string"))]
            case .integer: p = [("type", .string("integer"))]
            case .choice(let values): p = [("type", .string("string")), ("enum", .array(values.map(OrderedJSON.string)))]
            }
            p.append(("description", .string(f.about)))
            return (f.name, .object(p))
        }
        return .object([
            ("type", .string("object")), ("properties", .object(properties)),
            ("required", .array(required ? skill.fields.filter(\.required).map { .string($0.name) } : [])),
            ("additionalProperties", .bool(false)),
        ])
    }

    /// One call to `skill`: `{"route": "skill", "skill": <name>, "fields": {...}}` (`route` only with `routeKey`, for
    /// the router's answer shape).
    public static func call(_ skill: SkillDefinition, routeKey: Bool = false, required: Bool = true) -> OrderedJSON {
        var properties: [(String, OrderedJSON)] = []
        if routeKey { properties.append(("route", .object([("type", .string("string")), ("enum", .array([.string("skill")]))]))) }
        properties += [
            ("skill", .object([("type", .string("string")), ("enum", .array([.string(skill.name)]))])),
            ("fields", fields(skill, required: required)),
        ]
        return .object([
            ("type", .string("object")), ("properties", .object(properties)),
            ("required", .array(properties.map { .string($0.0) })), ("additionalProperties", .bool(false)),
        ])
    }

    /// Any one call among `skills`, each with only its own fields.
    public static func anyOfCalls(_ skills: [SkillDefinition] = SkillCatalog.all, routeKey: Bool = false,
                                  required: Bool = true) -> OrderedJSON {
        .object([("anyOf", .array(skills.map { call($0, routeKey: routeKey, required: required) }))])
    }

    /// The Claude tool name: tool names allow only letters, digits, `_` and `-`, so the dot becomes `__`
    /// (`messages.read_thread` is `messages__read_thread`).
    public static func toolName(_ skill: SkillDefinition) -> String { skill.name.replacingOccurrences(of: ".", with: "__") }

    public static func skill(forToolName name: String, catalog: [SkillDefinition] = SkillCatalog.all) -> SkillDefinition? {
        catalog.first { toolName($0) == name }
    }

    /// A Claude tool definition: name, description, and the skill's fields as `input_schema`. The tool input is the
    /// `fields` object; decode it with `SkillCall.decode(["skill": skill.name, "fields": input])`.
    public static func claudeTool(_ skill: SkillDefinition) -> OrderedJSON {
        .object([
            ("name", .string(toolName(skill))),
            ("description", .string(skill.about)),
            ("input_schema", fields(skill)),
        ])
    }
}
