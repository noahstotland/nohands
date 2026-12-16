import Foundation

/// What `nohands-cli mcp` does on the Mac for one `tools/call` the server could not answer by itself (plan F10).
public enum MCPWork: Equatable, Sendable {
    /// A `run_phrase` that matched the grammar and does not ask first.
    case actions([Action])
    /// Read the front app's elements.
    case observe
    /// An offered skill that `SkillGuard` runs at once: run it through `SkillRunner` with no consent object.
    case skill(SkillCall)
}

/// What to do with one line from the client.
public enum MCPStep: Equatable, Sendable {
    /// A notification, a blank line or a stray response: write nothing.
    case none
    /// Write this line.
    case reply(String)
    /// Do this, then write `MCPServer.result(id:text:isError:)`.
    case work(id: OrderedJSON, MCPWork)
}

/// The Model Context Protocol over stdio for `nohands-cli mcp` (plan F10): JSON-RPC 2.0, one message a line. Pure: it
/// decodes a line, answers what needs no Mac (`initialize`, `ping`, `tools/list`, `parse`, every refusal) and hands the
/// rest to the CLI as `MCPWork`.
///
/// Decision D2: only skills of class `none` are offered, and not `shortcuts.run` (a named Shortcut can do anything,
/// a send included, with no yes). Skills run with no consent object, so another agent's model can never confirm a
/// send; anything `SkillGuard` would not run at once is refused here. A result is a status line, never what a lookup
/// found: a recipient must be a phone number or an email address the caller gave, and a choice among matches is refused.
public struct MCPServer: Sendable {
    public static let protocolVersion = "2025-06-18"
    static let knownVersions: Set<String> = ["2025-06-18", "2025-03-26", "2024-11-05"]
    public static let excluded: Set<String> = ["shortcuts.run"]
    public static let askUser = "ask the user to do this in NoHands"
    static let contactLine = "refused: couldn't pick a single contact; give a phone number or email address, or \(askUser)"
    static let consentLine = "refused: this needs the user's yes; \(askUser)"
    static let choiceLine = "refused: more than one thing matches; \(askUser)"

    public let version: String
    public let policy: SkillPolicy
    let grammar: CommandGrammar

    public init(version: String, policy: SkillPolicy = .safe, grammar: CommandGrammar = CommandGrammar()) {
        self.version = version; self.policy = policy; self.grammar = grammar
    }

    /// The skills a client may call: class `none`, not step-only, not excluded.
    public static var offeredSkills: [SkillDefinition] {
        SkillCatalog.all.filter { $0.consequence == .none && !$0.stepOnly && !excluded.contains($0.name) }
    }

    public func handle(_ line: String) -> MCPStep {
        if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .none }
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) else {
            return .reply(Self.error(.null, -32700, "parse error"))
        }
        guard let request = object as? [String: Any], request["jsonrpc"] as? String == "2.0" else {
            return .reply(Self.error(.null, -32600, "invalid request"))
        }
        guard request["method"] != nil else { return .none }   // a response: this server sends no requests
        guard let method = request["method"] as? String else { return .reply(Self.error(.null, -32600, "invalid request")) }
        guard let rawID = request["id"] else { return .none }   // a notification never gets a reply
        guard let id = Self.id(rawID) else { return .reply(Self.error(.null, -32600, "invalid request")) }
        let params = request["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            return .reply(Self.reply(id, .object([
                ("protocolVersion", .string(Self.knownVersions.contains(asked) ? asked : Self.protocolVersion)),
                ("capabilities", .object([("tools", .object([]))])),
                ("serverInfo", .object([("name", .string("nohands")), ("version", .string(version))])),
                ("instructions", .string("Drives this Mac through NoHands: its command grammar, the front app's elements, "
                    + "and skills that read nothing private. Anything that sends, deletes, pays, reads private data or "
                    + "needs the user's yes is refused: \(Self.askUser).")),
            ])))
        case "ping": return .reply(Self.reply(id, .object([])))
        case "tools/list": return .reply(Self.reply(id, .object([("tools", .array(Self.tools))])))
        case "tools/call": return call(id, params)
        default: return .reply(Self.error(id, -32601, "method not found"))
        }
    }

    func call(_ id: OrderedJSON, _ params: [String: Any]) -> MCPStep {
        guard let name = params["name"] as? String else { return .reply(Self.error(id, -32602, "tools/call needs a name")) }
        let arguments: [String: Any]
        switch params["arguments"] {
        case nil, is NSNull: arguments = [:]
        case let o as [String: Any]: arguments = o
        default: return .reply(Self.error(id, -32602, "arguments must be an object"))
        }
        func refuse(_ text: String) -> MCPStep { .reply(Self.result(id: id, text: text, isError: true)) }
        func phrase() -> String? {
            guard arguments.keys.allSatisfy({ $0 == "phrase" }), let p = arguments["phrase"] as? String,
                  !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, p.count <= SkillCall.maxText else { return nil }
            return p
        }
        switch name {
        case "parse":
            guard let p = phrase() else { return refuse("refused: parse needs a phrase") }
            return .reply(Self.result(id: id, text: describe(p), isError: false))
        case "run_phrase":
            guard let p = phrase() else { return refuse("refused: run_phrase needs a phrase") }
            guard let match = grammar.match(p) else { return refuse("refused: not a NoHands command; check it with parse") }
            guard match.confirm == nil else { return refuse("refused: this phrase asks first; \(Self.askUser)") }
            return .work(id: id, .actions(match.actions))
        case "observe":
            return .work(id: id, .observe)
        default:
            let offered = Self.offeredSkills
            guard let skill = SkillSchema.skill(forToolName: name, catalog: offered) else {
                return .reply(Self.error(id, -32602, "no tool called \(SkillRejection.clean(name))"))
            }
            let call: SkillCall
            do { call = try SkillCall.decode(["skill": skill.name, "fields": arguments], catalog: offered) } catch {
                return refuse("refused: \(error.reason)")
            }
            if let r = call.text("recipient") {
                let handle = skill.name.hasPrefix("mail.") ? MailSkill.address(r) : MessagesSkill.handle(r)
                if handle == nil { return refuse(Self.contactLine) }
            }
            guard SkillGuard.decide(call, policy: policy, catalog: offered) == .run else { return refuse(Self.consentLine) }
            return .work(id: id, .skill(call))
        }
    }

    /// What the grammar would do, as `nohands-cli parse` prints it.
    func describe(_ phrase: String) -> String {
        if let match = grammar.match(phrase) { return "\(match.actions)\(match.confirm == nil ? "" : " (asks first)")" }
        if let message = grammar.rejection(phrase) { return "rejected: \(message)" }
        return "no match: not a NoHands command"
    }

    /// A skill's result as a status line: never its data, its HUD line (which may name what a lookup found) or a
    /// choice's options.
    public static func status(_ result: SkillResult, skill: String) -> (text: String, isError: Bool) {
        switch result {
        case .done, .value: ("done: \(skill)", false)
        case .needsChoice: (choiceLine, true)
        case .failed(let line): ("failed: \(line)", true)
        }
    }

    static var tools: [OrderedJSON] {
        let phrase = OrderedJSON.object([
            ("type", .string("object")),
            ("properties", .object([("phrase", .object([("type", .string("string")),
                                                         ("description", .string("a NoHands command as the user would say it"))]))])),
            ("required", .array([.string("phrase")])), ("additionalProperties", .bool(false)),
        ])
        let empty = OrderedJSON.object([("type", .string("object")), ("properties", .object([])),
                                        ("additionalProperties", .bool(false))])
        func tool(_ name: String, _ about: String, _ schema: OrderedJSON) -> OrderedJSON {
            .object([("name", .string(name)), ("description", .string(about)), ("inputSchema", schema)])
        }
        return [
            tool("parse", "What a NoHands command phrase would do, without doing it: its actions (\"(asks first)\" "
                 + "when it waits for a spoken yes), \"rejected: …\" or no match", phrase),
            tool("run_phrase", "Run one NoHands command on this Mac (\"open safari\", \"new tab\", \"scroll down\"). "
                 + "A phrase that asks first is refused", phrase),
            tool("observe", "The front app's window title, URL and numbered elements, as NoHands' task loop reads them", empty),
        ] + offeredSkills.map { tool(SkillSchema.toolName($0), $0.about, SkillSchema.fields($0)) }
    }

    public static func result(id: OrderedJSON, text: String, isError: Bool) -> String {
        reply(id, .object([
            ("content", .array([.object([("type", .string("text")), ("text", .string(text))])])), ("isError", .bool(isError)),
        ]))
    }

    static func reply(_ id: OrderedJSON, _ result: OrderedJSON) -> String {
        OrderedJSON.object([("jsonrpc", .string("2.0")), ("id", id), ("result", result)]).serialized
    }

    static func error(_ id: OrderedJSON, _ code: Int, _ message: String) -> String {
        OrderedJSON.object([("jsonrpc", .string("2.0")), ("id", id),
                            ("error", .object([("code", .int(code)), ("message", .string(message))]))]).serialized
    }

    /// A JSON-RPC id: a string or an integer (null only for errors). Nil for anything else.
    static func id(_ raw: Any) -> OrderedJSON? {
        switch raw {
        case let s as String: return .string(s)
        case let n as NSNumber where CFGetTypeID(n) != CFBooleanGetTypeID():
            return Int(exactly: n.doubleValue).map(OrderedJSON.int)
        default: return nil
        }
    }
}
