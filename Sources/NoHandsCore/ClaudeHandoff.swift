import Foundation

/// Every use NoHands has for a model. Each client factory asks `ModelRoute.host` for its use, so which host a request
/// can reach is decided in one table (plan L6).
public enum ModelUse: String, Sendable, CaseIterable {
    /// The task loop's resolver: the classic loop on either backend, the conversation loop on Claude.
    case task
    /// The local router's one call, its chain plan, a short task's choice, and the speculative start of the router.
    case router, chainPlan, shortTask, speculation
    /// The answer to a question about something a skill read (plan C6).
    case answer
    /// Writing a message from the user's words and a thread (plan L3), and edits to it on the draft card (plan C4).
    case writer, draftEdit
    /// The rewrite commands on selected text.
    case rewrite
    /// A request the local side cannot do, run as a Claude task (plan L6).
    case handoff
}

/// Where a model request may go: the local model on loopback, or Claude.
public enum ModelHost: Equatable, Sendable { case loopback, claude }

public enum ModelRoute {
    /// The host a request for `use` goes to, or nil when nothing may be sent. With `intentBackend` `local` this is
    /// never `.claude`, for any use.
    public static func host(for use: ModelUse, config: AppConfig) -> ModelHost? {
        let first: ModelHost?
        switch config.effectiveBackend {
        case .claude: first = .claude
        case .local: first = .loopback
        case .off: first = nil
        }
        switch use {
        case .task, .rewrite: return first
        // The router and what follows it run only on the local path, and only on loopback.
        case .router, .chainPlan, .shortTask, .speculation: return first == nil ? nil : .loopback
        case .answer, .writer, .draftEdit:
            guard let first else { return nil }
            return config.privateCompose ? .loopback : first
        case .handoff: return ClaudeHandoff.claudeConfig(config) == nil ? nil : .claude
        }
    }
}

/// What happens to a request no skill, command, chain or menu item on the Mac can do (plan L6). Pure, so the rule is
/// tested without a pipeline. The daily cost cap (plan H2, `claudeCapped`) sits beside the key check: a spent budget
/// keeps `auto` on the local model.
public enum ClaudeHandoff {
    public enum Decision: Equatable, Sendable {
        /// Run the request as a Claude task under this config.
        case claude(AppConfig)
        /// One line on the row; nothing is sent.
        case tell(String)
    }

    /// `auto` with no key.
    public static let noKeyLine = "can't do that on the local model: set a Claude API key and Claude will"
    /// `auto` with a key, while today's Claude spend is at `claudeDailyCapUSD`.
    public static let cappedLine = "can't do that on the local model: today's Claude cap is spent"
    /// `local` (and anything else that never hands off).
    public static let localOnlyLine = "can't do that on the local model: choose Model > Local, then Claude"

    /// The config a hand-off runs under: `auto` with a key, made explicit as `claude`; nil when nothing may go to Claude.
    public static func claudeConfig(_ config: AppConfig) -> AppConfig? {
        guard config.intentBackend == .auto, !(config.anthropicAPIKey ?? "").isEmpty, !config.claudeCapped else { return nil }
        var claude = config
        claude.intentBackend = .claude
        return claude
    }

    /// The config Claude tasks run under, as the backend or by hand-off; nil when no task can reach Claude. The menu
    /// reads it for the usage line, the screenshot row and the Screen Recording prompt.
    public static func taskConfig(_ config: AppConfig) -> AppConfig? {
        config.effectiveBackend == .claude ? config : claudeConfig(config)
    }

    public static func decide(_ config: AppConfig) -> Decision {
        if let claude = claudeConfig(config) { return .claude(claude) }
        guard config.intentBackend == .auto else { return .tell(localOnlyLine) }
        return (config.anthropicAPIKey ?? "").isEmpty ? .tell(noKeyLine) : .tell(cappedLine)
    }
}

/// `privateCompose` (plan L6, decision D5): while Claude runs a task, what skills read from private context stays on
/// the Mac. Claude gets a stand-in line; a reported message is written by the local writer and an answer by the local
/// model. The screen (elements and the picture) is still sent.
public enum PrivateCompose {
    /// A reported message with no local writer to write it: nothing is sent.
    public static let noWriterLine = "privateCompose needs the local model to write this: start Ollama, or turn privateCompose off"
    /// A private read found several matches: the names stay on the Mac.
    public static let choiceLine = "more than one match on this Mac: ask the user to say the full name"

    /// Whether a task run under `config` keeps private reads and memory out of its requests.
    public static func withholds(_ config: AppConfig) -> Bool {
        config.privateCompose && config.effectiveBackend == .claude
    }

    /// Whether `call`'s result is private context: a skill whose class is `reads_private`.
    public static func isPrivate(_ call: SkillCall, catalog: [SkillDefinition] = SkillCatalog.all) -> Bool {
        catalog.first { $0.name == call.name }?.consequence == .readsPrivate
    }

    /// A call whose message the local writer composes: the user's words, reported.
    public static func composesLocally(_ call: SkillCall) -> Bool { call.text("wording") == "reported" }

    /// What Claude reads in place of a private result. Only words Claude already sent come back (the person it named).
    public static func standIn(for call: SkillCall, answered: Bool = false) -> String {
        standIn(skill: call.name, recipient: call.text("recipient"), answered: answered)
    }

    public static func standIn(skill: String, recipient: String? = nil, answered: Bool = false) -> String {
        let what: String
        switch skill {
        case "messages.read_thread": what = "a thread" + (recipient.map { " with \(String($0.prefix(60)))" } ?? "")
        case "mail.read_message", "mail.search", "mail.draft_reply": what = "mail"
        case "contacts.find": what = "contacts"
        case "calendar.list": what = "the calendar"
        case "reminders.list": what = "reminders"
        case "clipboard.read": what = "the clipboard"
        default: what = "private content"
        }
        let next = answered
            ? "the answer was shown to the user on this Mac: finish with done"
            : "to write from it, send with the user's own words as body and wording reported; it is written on this Mac"
        return "\(what) was read on this Mac and kept there (privateCompose); \(next)"
    }
}
