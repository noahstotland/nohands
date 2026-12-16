import Foundation
import CoreGraphics

/// Teach mode's tools (plan U2). A teach request offers these in place of `definitions`: the agent reads, marks the
/// screen and says one line per step, and acts only through `do_it` when the user says "do it for me". Offered
/// only in teach mode, so the everyday tool list (and its cached prefix) stays as it was.
extension AgentTools {
    public static let annotate = "annotate", showStep = "show_step"
    static let teachOffered: Set<String> = [read, annotate, showStep, ConversationTools.askUser, ConversationTools.done,
                                             ConversationTools.stuck]
    static let teachOnly = "teach mode: point and explain with annotate and show_step; the user does the step"

    static let annotateFields = [
        Field("shape", .choice(TeachMark.Shape.allCases.map(\.rawValue)), required: true,
              "circle rings the target, arrow points at it, label puts the words next to it."),
        Field("number", .integer, "The element's number in the newest element list."),
        Field("x", .number, "Only when the list lacks the target: a point's x in the picture."),
        Field("y", .number, "A point's y in the picture."),
        Field("label", .text, "A few plain words beside the mark (needed for label), at most \(TeachMark.labelLimit) characters."),
    ]

    static let showStepFields = [
        Field("line", .text, required: true, "One short spoken sentence: the one thing to do now, naming what to "
              + "click or press as the screen shows it."),
        expect,
    ]

    /// The teach request's tools, in a fixed order.
    public static let teachDefinitions: OrderedJSON = .array([
        readTool.definition,
        Screen(name: annotate,
               about: "Mark something on the screen for the user: a circle, an arrow or a short label at an element by its "
                   + "number, or at a point of the picture when the list lacks it. Changes nothing. Marks stay until the "
                   + "step ends. Give number, or x and y, never both.",
               fields: annotateFields) { _ in refuse("") }.definition,
        ConversationTools.tool(showStep,
                               "Show and say the step's line, then wait for the user to do it. Ends the turn. The app "
                               + "decides when it is done (expect met, or the user acted and the screen changed, or they "
                               + "say next) and sends the fresh screen. Call it once per step, after its annotate calls.",
                               .object([
                                   ("type", .string("object")),
                                   ("properties", .object(showStepFields.map { ($0.name, $0.schema) } + [
                                       ("do_it", .object([
                                           ("type", .string("object")),
                                           ("description", .string("The step as one screen tool call, run only if the "
                                                                   + "user says \"do it for me\": tool and its input.")),
                                           ("properties", .object([
                                               ("tool", .object([("type", .string("string")),
                                                                 ("enum", .array(screen.map { .string($0.name) }))])),
                                               ("input", .object([("type", .string("object"))])),
                                           ])),
                                           ("required", .array([.string("tool"), .string("input")])),
                                           ("additionalProperties", .bool(false)),
                                       ])),
                                   ])),
                                   ("required", .array([.string("line")])),
                                   ("additionalProperties", .bool(false)),
                               ])),
        ConversationTools.tool(ConversationTools.askUser,
                               "Ask the user one short question when the request does not say what they want to learn. "
                               + "Their spoken answer comes back after \"User answered:\".",
                               ConversationTools.textSchema("question", "One short question.")),
        ConversationTools.tool(ConversationTools.done,
                               "The walk is over: the user did the last step, or the screen shows the goal met.",
                               ConversationTools.textSchema("summary", "One short sentence for the user.")),
        ConversationTools.tool(ConversationTools.stuck,
                               "End the walk: the screen cannot get there, or the request is not something to teach.",
                               ConversationTools.textSchema("reason", "One short sentence for the user: why.")),
    ])

    /// The input's fields checked against `fields`: unknown keys, wrong types and missing required ones are refused.
    private static func checked(_ input: String, _ fields: [Field], tool: String) -> Result<[String: Any], TeachRefusal> {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] else {
            return .failure(.init("input was not a JSON object"))
        }
        var given: [String: Any] = [:]
        for key in object.keys.sorted() {
            let value = object[key]!
            guard let field = fields.first(where: { $0.name == key }) else {
                return .failure(.init("\(tool) has no field \(SkillRejection.clean(key))"))
            }
            if value is NSNull { continue }
            if let why = field.misfit(value, tool: tool) { return .failure(.init(why)) }
            given[key] = value
        }
        if let missing = fields.first(where: { $0.required && given[$0.name] == nil }) {
            return .failure(.init("\(tool) needs \(missing.name)"))
        }
        return .success(given)
    }

    static func decodeAnnotate(_ input: String) -> ConversationCall {
        let o: [String: Any]
        switch checked(input, annotateFields, tool: annotate) {
        case .success(let v): o = v
        case .failure(let r): return .rejected(r.reason)
        }
        let shape = TeachMark.Shape(rawValue: o["shape"] as! String)!
        let target: TeachMark.Target
        switch (o["number"].flatMap(Field.integer), o["x"] as? NSNumber, o["y"] as? NSNumber) {
        case (let n?, nil, nil) where n >= 1: target = .element(n)
        case (nil, let x?, let y?): target = .point(CGPoint(x: x.doubleValue, y: y.doubleValue))
        default: return .rejected("annotate needs number, or x and y")
        }
        let mark = TeachMark(shape: shape, target: target, label: o["label"] as? String)
        if shape == .label, mark.label == nil { return .rejected("annotate label needs label") }
        return .annotate(mark)
    }

    static func decodeShowStep(_ input: String) -> ConversationCall {
        guard var object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] else {
            return .rejected("input was not a JSON object")
        }
        let doIt = object.removeValue(forKey: "do_it")
        guard let rest = try? JSONSerialization.data(withJSONObject: object), let text = String(data: rest, encoding: .utf8) else {
            return .rejected("show_step could not be read")
        }
        let o: [String: Any]
        switch checked(text, showStepFields, tool: showStep) {
        case .success(let v): o = v
        case .failure(let r): return .rejected(r.reason)
        }
        let line = ClaudeRequestBuilder.sanitize(o["line"] as! String, limit: TeachStep.lineLimit).trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return .rejected("show_step needs line") }
        let expect: ExpectedOutcome?
        switch ExpectedOutcome.decode(o["expect"]) {
        case .success(let e): expect = e
        case .failure(let e): return .rejected(e.reason)
        }
        var step = TeachStep(line: line, expect: expect)
        if let doIt, !(doIt is NSNull) {
            // The step as the user would have had it run: one screen tool, through the same decoder and guards.
            guard let call = doIt as? [String: Any], Set(call.keys) == ["tool", "input"], let name = call["tool"] as? String,
                  let tool = screen.first(where: { $0.name == name }), let input = call["input"] as? [String: Any] else {
                return .rejected("do_it needs tool (a screen tool) and input")
            }
            guard case .act(let action, let after) = tool.decode(input) else {
                if case .rejected(let why) = tool.decode(input) { return .rejected("do_it: \(why)") }
                return .rejected("do_it could not be read")
            }
            step.doIt = action
            step.doItExpect = after
        }
        return .showStep(step)
    }
}
