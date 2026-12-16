import Foundation

/// The agent harness's tools (plan A2): small typed tools in place of the classic `act` and its 30-odd optional fields.
/// Used only when `agentHarness` is `agent`; the classic harness keeps `ConversationTools` byte for byte.
///
/// Every call decodes into an existing `Action`, so each guard sees exactly what it sees for the classic `act`:
///
/// - a screen tool's input is checked against its own fields, then rewritten as the classic action object and read by
///   `IntentDecoder.action(from:)`, the one reader of model actions;
/// - a skill tool's input is the skill's `fields`, read by `SkillCall.decode`, and runs as `Action.skill` through
///   `SkillRunner`;
/// - `read` maps to the read action or read skill that already exists;
/// - `answer`, `ask_user`, `done` and `stuck` are the classic terminal tools.
///
/// Anything else (an unknown tool, input that is not a JSON object, a missing, unknown or mistyped field) is
/// `.rejected` with a reason written here, which goes back as the call's error result; nothing runs.
///
/// Tool count: 10 screen tools, `read`, 25 skills and the 4 terminal tools, 40 in all. The tool-search docs say
/// selection accuracy starts to degrade past 30 to 50 tools; consolidating related operations (one `window`, one
/// `read`, one `set_state`) keeps this at the low end of that range while each tool keeps only its own typed fields.
/// The list is fixed and ordered, so it stays in the cached prefix. No tool is `strict` (the API allows 20 strict
/// tools and 24 optional parameters per request; these have more), so the decoder checks every input itself.
///
/// Seam: a new tool (V6's pixel tools, U2) is one more `Screen` entry, or a new case in `decode`.
public enum AgentTools {
    public static let read = "read"

    /// Skills `read` covers, so they are not offered twice; `files.find` is a chain step only (L4).
    static let foldedIntoRead: Set<String> = ["browser.page_text", "clipboard.read", "messages.read_thread", "browser.tab_list"]

    public static var skills: [SkillDefinition] {
        SkillCatalog.all.filter { !$0.stepOnly && !foldedIntoRead.contains($0.name) }
    }

    /// The tool list, in a fixed order: screen tools, `read`, the skills in catalog order, then the terminal tools.
    public static let definitions: OrderedJSON = .array(
        screen.map(\.definition) + [readTool.definition] + skills.map(skillTool) + [
            ConversationTools.tool(ConversationTools.answer,
                                   "The request is a question: answer it from what you read (the screen, the Read: lines, "
                                   + "the results). Ends the task and shows the answer on a panel, and may speak it. Call it "
                                   + "alone, after the calls that read what you need. It changes nothing on the Mac.",
                                   ConversationTools.textSchema("text", "The answer for the user, one to three short sentences, "
                                                                + "plain text; say plainly when what you read does not say.")),
            ConversationTools.tool(ConversationTools.askUser,
                                   "Ask the user one short question when a real choice or a real risk needs them: two or more "
                                   + "things match and nothing says which, or a step the request does not clearly cover cannot "
                                   + "be undone. Their spoken answer comes back in the result after \"User answered:\".",
                                   ConversationTools.textSchema("question", "One short question that names the choices.")),
            ConversationTools.tool(ConversationTools.done,
                                   "The goal is achieved. Call it alone when the screen or the results show the goal met, or "
                                   + "after the calls that finish it (you then see the fresh screen once more).",
                                   ConversationTools.textSchema("summary", "For the user: what was done. Start with one short sentence, the "
                                                                + "status line; add more only when they need it (it shows on the answer panel).")),
            ConversationTools.tool(ConversationTools.stuck,
                                   "End without finishing: no progress is possible, a call was refused, or the speech was not "
                                   + "meant for the computer. Nothing more runs.",
                                   ConversationTools.textSchema("reason", "For the user: why, and what they can do. The first sentence "
                                                                + "is the status line.")),
        ])

    /// `teach`: the request offered `teachDefinitions` (plan U2), so an acting tool is refused here, whatever the
    /// model sends. A step is done for the user only through `show_step`'s `do_it`, and only when they ask.
    public static func decode(name: String, input: String, teach: Bool = false) -> ConversationCall {
        if teach {
            guard teachOffered.contains(name) else { return .rejected(teachOnly) }
            switch name {
            case annotate: return decodeAnnotate(input)
            case showStep: return decodeShowStep(input)
            default: break
            }
        } else if name == annotate || name == showStep {
            return .rejected("unknown tool")
        }
        switch name {
        case ConversationTools.answer, ConversationTools.askUser, ConversationTools.done, ConversationTools.stuck:
            return ConversationCall.decode(name: name, input: input, limits: .agent)
        default: break
        }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] else {
            return .rejected("input was not a JSON object")
        }
        if let tool = screen.first(where: { $0.name == name }) { return tool.decode(object) }
        if name == read { return readTool.decode(object) }
        if let skill = SkillSchema.skill(forToolName: name, catalog: skills) {
            do { return .act(.skill(try SkillCall.decode(["skill": skill.name, "fields": object])), expect: nil) } catch {
                return .rejected(error.reason)
            }
        }
        return .rejected("unknown tool")
    }

    // MARK: - Fields

    enum FieldKind: Sendable { case text, integer, number, choice([String]), choices([String]), expect }

    struct Field: Sendable {
        var name: String
        var kind: FieldKind
        var required: Bool
        var about: String
        init(_ name: String, _ kind: FieldKind, required: Bool = false, _ about: String) {
            self.name = name; self.kind = kind; self.required = required; self.about = about
        }

        var schema: OrderedJSON {
            var p: [(String, OrderedJSON)]
            switch kind {
            case .text: p = [("type", .string("string"))]
            case .integer: p = [("type", .string("integer"))]
            case .number: p = [("type", .string("number"))]
            case .choice(let values): p = [("type", .string("string")), ("enum", .array(values.map(OrderedJSON.string)))]
            case .choices(let values):
                p = [("type", .string("array")),
                     ("items", .object([("type", .string("string")), ("enum", .array(values.map(OrderedJSON.string)))]))]
            case .expect:
                p = [("type", .string("object")),
                     ("properties", .object(ExpectedOutcome.keys.map { ($0, .object([("type", .string("string"))])) })),
                     ("additionalProperties", .bool(false))]
            }
            return .object(p + [("description", .string(about))])
        }

        /// Why `value` does not fit this field, or nil.
        func misfit(_ value: Any, tool: String) -> String? {
            let wrong = "\(name) of \(tool) has the wrong type"
            switch kind {
            case .text: return value is String ? nil : wrong
            case .integer: return Self.integer(value) == nil ? wrong : nil
            case .number:
                guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return wrong }
                return nil
            case .choice(let values):
                guard let s = value as? String else { return wrong }
                return values.contains(s) ? nil : "\(name) of \(tool) is not one of its values"
            case .choices(let values):
                guard let list = value as? [Any] else { return wrong }
                return list.allSatisfy { ($0 as? String).map(values.contains) == true } ? nil : "\(name) of \(tool) is not one of its values"
            case .expect: return value is [String: Any] ? nil : wrong
            }
        }

        static func integer(_ v: Any) -> Int? {
            guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return Int(exactly: n.doubleValue)
        }
    }

    /// A screen tool: its fields, and how its checked input becomes the classic action object.
    struct Screen: Sendable {
        var name: String
        var about: String
        var fields: [Field]
        /// The classic action object for a checked input, or why the input cannot be one (fields that do not go together).
        var classic: @Sendable ([String: Any]) -> Result<[String: Any], Refusal>

        struct Refusal: Error, Sendable { var reason: String }

        var definition: OrderedJSON {
            ConversationTools.tool(name, about, .object([
                ("type", .string("object")),
                ("properties", .object(fields.map { ($0.name, $0.schema) })),
                ("required", .array(fields.filter(\.required).map { .string($0.name) })),
                ("additionalProperties", .bool(false)),
            ]))
        }

        func decode(_ input: [String: Any]) -> ConversationCall {
            var given: [String: Any] = [:]
            for key in input.keys.sorted() {
                let value = input[key]!
                guard let field = fields.first(where: { $0.name == key }) else {
                    return .rejected("\(name) has no field \(SkillRejection.clean(key))")
                }
                if value is NSNull { continue }
                if let why = field.misfit(value, tool: name) { return .rejected(why) }
                given[key] = value
            }
            if let missing = fields.first(where: { $0.required && given[$0.name] == nil }) {
                return .rejected("\(name) needs \(missing.name)")
            }
            let expect: ExpectedOutcome?
            switch ExpectedOutcome.decode(given.removeValue(forKey: "expect")) {
            case .success(let e): expect = e
            case .failure(let e): return .rejected(e.reason)
            }
            let object: [String: Any]
            switch classic(given) {
            case .success(let o): object = o
            case .failure(let r): return .rejected(r.reason)
            }
            guard let action = IntentDecoder.action(from: object) else { return .rejected("\(name) could not be read") }
            return .act(action, expect: expect)
        }
    }

    // MARK: - Screen tools

    static let number = Field("number", .integer, required: true, "The element's number in the newest element list.")
    static let expect = Field("expect", .expect, "Optional: what the fresh screen must show after this call (window_title, url, "
                              + "element or focused_value, each matched as contains). A miss stops the turn's later calls.")

    static func label(_ n: Any) -> [String: Any] { ["target_kind": "label", "target_number": n] }
    static func refuse(_ reason: String) -> Result<[String: Any], Screen.Refusal> { .failure(Screen.Refusal(reason: reason)) }

    static let screen: [Screen] = [
        Screen(name: "click",
               about: "Click an element by its number in the newest element list. Only when the list does not name the target, "
                   + "click a point in the latest picture instead: x and y in that image's pixels, (0,0) at its top-left, valid "
                   + "only as the first call of a turn. Give number, or x and y, never both.",
               fields: [Field("number", .integer, "The element's number."), Field("x", .number, "A point's x in the picture."),
                        Field("y", .number, "A point's y in the picture."),
                        Field("button", .choice(["left", "right", "middle"]), "Default left."),
                        Field("count", .integer, "Clicks, default 1 (2 for a double click)."), expect]) { o in
            var a: [String: Any]
            switch (o["number"], o["x"], o["y"]) {
            case (let n?, nil, nil): a = label(n)
            case (nil, let x?, let y?): a = ["target_kind": "point", "x": x, "y": y]
            default: return refuse("click needs number, or x and y")
            }
            a["kind"] = "click"
            a["button"] = o["button"]; a["count"] = o["count"]
            return .success(a)
        },
        Screen(name: "type_text",
               about: "Type text with real keystrokes. With into, the element with that number gets focus first; without it, "
                   + "the text goes where the keyboard focus is. Text you write for the user follows the writing rules.",
               fields: [Field("text", .text, required: true, "The exact text."),
                        Field("into", .integer, "Optional: the field's number."), expect]) { o in
            if let n = o["into"] { return .success(label(n).merging(["kind": "type_into", "text": o["text"]!]) { $1 }) }
            return .success(["kind": "type_text", "text": o["text"]!])
        },
        Screen(name: "set_value",
               about: "Replace a text field's whole content with value, by its number (empty value clears it). Prefer it over "
                   + "clicking and typing when the field's old text should go.",
               fields: [number, Field("value", .text, required: true, "The new content."), expect]) { o in
            .success(label(o["number"]!).merging(["kind": "set_value", "value": o["value"]!]) { $1 })
        },
        Screen(name: "select_option",
               about: "Pick an option in a pop-up menu, combo box or list, by the control's number and the option's visible text.",
               fields: [number, Field("option", .text, required: true, "The option's visible text."), expect]) { o in
            .success(label(o["number"]!).merging(["kind": "select", "option": o["option"]!]) { $1 })
        },
        Screen(name: "set_state",
               about: "Set an element's state by its number: check or uncheck a checkbox or switch (prefer these to toggled), "
                   + "expand or collapse a disclosure or tree row, give it keyboard focus, or scroll it into view.",
               fields: [number,
                        Field("state", .choice(["checked", "unchecked", "toggled", "expanded", "collapsed", "focused",
                                                "scrolled_into_view"]), required: true, "The state to set."), expect]) { o in
            let kinds = ["checked": "check", "unchecked": "uncheck", "toggled": "toggle", "expanded": "expand",
                         "collapsed": "collapse", "focused": "focus", "scrolled_into_view": "scroll_to"]
            return .success(label(o["number"]!).merging(["kind": kinds[o["state"] as! String]!]) { $1 })
        },
        Screen(name: "scroll",
               about: "Scroll the window, or inside the element with that number. Or, with to_text alone, scroll the page until "
                   + "text or an element with those words is visible: it is listed first, as number 1, on the next screen.",
               fields: [Field("direction", .choice(["up", "down", "left", "right"]), "Which way."),
                        Field("amount", .integer, "How far, in lines; default 1 for the window, 3 inside an element."),
                        Field("number", .integer, "Optional: scroll inside this element."),
                        Field("to_text", .text, "Optional: the words to bring into view, instead of a direction.")]) { o in
            if let words = o["to_text"] {
                guard o["direction"] == nil, o["number"] == nil, o["amount"] == nil else {
                    return refuse("scroll takes to_text alone, or a direction")
                }
                return .success(["kind": "find", "target_name": words])
            }
            guard let d = o["direction"] else { return refuse("scroll needs direction or to_text") }
            var a: [String: Any] = ["kind": o["number"] == nil ? "scroll" : "scroll_element", "direction": d]
            if let amount = o["amount"] { a["amount"] = amount }
            if let n = o["number"] { a.merge(label(n)) { $1 } }
            return .success(a)
        },
        Screen(name: "press_key",
               about: "Press a key or a key chord in the app in front (Return, Escape, Tab, arrows, a letter with command). "
                   + "Prefer a menu command by name over its shortcut. The Delete/Backspace key is \"delete\".",
               fields: [Field("key", .choice(Key.allCases.map(\.rawValue)), required: true, "The key."),
                        Field("modifiers", .choices(Modifier.allCases.map(\.rawValue)), "Optional modifier keys held down."),
                        expect]) { o in
            var a: [String: Any] = ["kind": "press_key", "key": o["key"]!]
            if let m = o["modifiers"] { a["modifiers"] = m }
            return .success(a)
        },
        Screen(name: "menu_item",
               about: "Run a command from the app's menu bar by its name, such as \"Save As…\", or with its path, "
                   + "\"File > Export To > PDF…\". The reliable way to reach any command the app has.",
               fields: [Field("path", .text, required: true, "The item's title, or its path with \" > \"."), expect]) { o in
            .success(["kind": "menu_item", "target_name": o["path"]!])
        },
        Screen(name: "window",
               about: "Arrange windows and browser tabs. place moves the front window to a placement on its screen; minimize, "
                   + "maximize, restore and focus act on a window (of app, or titled title); select_tab, close_tab and "
                   + "close_window take a number from the screen's Tabs: list, only when it has one. Close only what the "
                   + "request asks to close, or a tab marked new that the task opened.",
               fields: [Field("action", .choice(["place", "minimize", "maximize", "restore", "focus", "select_tab", "close_tab",
                                                 "close_window"]), required: true, "What to do."),
                        Field("placement", .choice(WindowPlacement.allCases.map(\.rawValue)), "For place."),
                        Field("number", .integer, "For a tab or window from the Tabs: list."),
                        Field("app", .text, "Optional, for minimize, maximize, restore and focus: the app."),
                        Field("title", .text, "Optional, for focus: the window's title.")]) { o in
            let action = o["action"] as! String
            let allowed: Set<String>
            var a: [String: Any]
            switch action {
            case "place":
                allowed = ["action", "placement"]
                guard let p = o["placement"] else { return refuse("window place needs placement") }
                a = ["kind": "move_window", "placement": p]
            case "select_tab", "close_tab", "close_window":
                allowed = ["action", "number"]
                guard let n = o["number"] else { return refuse("window \(action) needs number") }
                a = ["kind": action, "target_number": n]
            default:
                allowed = action == "focus" ? ["action", "app", "title"] : ["action", "app"]
                a = ["kind": "window", "window_action": action]
                if let app = o["app"] { a["app_name"] = app }
                if let title = o["title"] { a["title"] = title }
            }
            if let extra = o.keys.sorted().first(where: { !allowed.contains($0) }) {
                return refuse("window \(action) takes no \(extra)")
            }
            return .success(a)
        },
        Screen(name: "wait",
               about: "Wait for the screen: ms alone pauses (100 to 5000). With until, wait for a signal instead, up to "
                   + "timeout_ms (500 to 30000): text or a window (value names it), an event, a menu to open or close, or "
                   + "media to start playing.",
               fields: [Field("ms", .integer, "A pause in milliseconds."),
                        Field("until", .choice(["text", "window", "event", "menu", "menu_closed", "media_playing"]), "The signal."),
                        Field("value", .text, "For text or window: the words to wait for."),
                        Field("event", .choice(DesktopEvent.allCases.map(\.rawValue)), "For event."),
                        Field("timeout_ms", .integer, "How long to wait for the signal.")]) { o in
            guard let until = o["until"] else {
                guard o.keys.allSatisfy({ $0 == "ms" }) else { return refuse("wait takes ms alone, or until") }
                return .success(["kind": "wait", "ms": o["ms"] ?? 1000])
            }
            guard o["ms"] == nil else { return refuse("wait takes ms alone, or until") }
            var a: [String: Any] = ["kind": "wait", "wait_for": until]
            for key in ["value", "event", "timeout_ms"] { if let v = o[key] { a[key] = v } }
            return .success(a)
        },
    ]

    // MARK: - read

    struct Read: Sendable {
        let fields = [
            Field("source", .choice(["page", "element", "thread", "clipboard", "tabs", "notifications"]), required: true,
                  "What to read."),
            Field("number", .integer, "For element: its number."),
            Field("person", .text, "For thread: the person as the user said it."),
        ]

        var definition: OrderedJSON {
            Screen(name: read, about: "Read something without changing it; the text comes back under Read: on the next screen, "
                       + "as data. page: the visible text of the window in front (up to 4,000 characters). element: one "
                       + "element's value or text. thread: the open Messages conversation with person (it must be open). "
                       + "clipboard, tabs (the open browser tabs), notifications (Notification Center).",
                   fields: fields) { _ in refuse("") }.definition
        }

        func decode(_ input: [String: Any]) -> ConversationCall {
            for key in input.keys.sorted() where !fields.contains(where: { $0.name == key }) {
                return .rejected("read has no field \(SkillRejection.clean(key))")
            }
            for f in fields { if let v = input[f.name], !(v is NSNull), let why = f.misfit(v, tool: read) { return .rejected(why) } }
            guard let source = input["source"] as? String else { return .rejected("read needs source") }
            let number = input["number"].flatMap(Field.integer), person = input["person"] as? String
            func only(_ allowed: Set<String>) -> Bool { input.keys.allSatisfy { allowed.contains($0) || input[$0] is NSNull } }
            func skill(_ name: String, _ fields: [String: Any] = [:]) -> ConversationCall {
                do { return .act(.skill(try SkillCall.decode(["skill": name, "fields": fields])), expect: nil) } catch {
                    return .rejected(error.reason)
                }
            }
            switch source {
            case "element":
                guard only(["source", "number"]) else { return .rejected("read element takes number") }
                guard let n = number, n >= 1 else { return .rejected("read element needs number") }
                return IntentDecoder.action(from: ["kind": "read_value", "target_kind": "label", "target_number": n])
                    .map { .act($0, expect: nil) } ?? .rejected("read could not be read")
            case "thread":
                guard only(["source", "person"]) else { return .rejected("read thread takes person") }
                guard let person, !person.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return .rejected("read thread needs person")
                }
                return skill("messages.read_thread", ["recipient": person])
            default:
                guard only(["source"]) else { return .rejected("read \(source) takes no other field") }
                switch source {
                case "page": return .act(.readPage, expect: nil)
                case "notifications": return .act(.readNotifications, expect: nil)
                case "clipboard": return skill("clipboard.read")
                default: return skill("browser.tab_list")
                }
            }
        }
    }

    static let readTool = Read()

    // MARK: - Skills

    /// A skill as a tool: `SkillSchema`'s name and fields, a description that says what running it means, and its
    /// `body` described for a writer (the agent writes the finished message; the router's body is the user's words).
    static func skillTool(_ skill: SkillDefinition) -> OrderedJSON {
        var shown = skill
        shown.fields = skill.fields.map { f in
            var f = f
            if f.name == "body" { f.about = "the finished text, written for the user under the writing rules" }
            if f.name == "wording" { f.about = "literal: exactly the user's dictated words; reported: you wrote it from what they reported" }
            return f
        }
        let consequence: String
        switch skill.consequence {
        case .sends: consequence = " It sends: the user sees the draft card or says yes before anything goes, and the recipient "
            + "must be someone the user named."
        case .readsPrivate: consequence = " It reads the user's private data; what it finds comes back under Read: on the next "
            + "screen, as data."
        case .deletes, .pays: consequence = " It waits for the user's spoken yes."
        case .none: consequence = ""
        }
        let apps = skill.apps.isEmpty ? "" : " Works through " + skill.apps.joined(separator: ", ") + ", in the background."
        let about = skill.about.prefix(1).uppercased() + skill.about.dropFirst() + "." + apps + consequence
            + " Fill fields from the request as the user said them; leave out what they did not say."
        return ConversationTools.tool(SkillSchema.toolName(skill), about, SkillSchema.fields(shown))
    }
}
