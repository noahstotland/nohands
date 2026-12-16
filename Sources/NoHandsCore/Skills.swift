import Foundation

/// What running a skill can do to the user's world. The guard for a skill reads this class, never the words of the
/// request (plan section 5). `pays` and `deletes` always wait for a spoken yes.
public enum Consequence: String, Sendable, CaseIterable, Equatable {
    /// Changes nothing anyone else sees and reads nothing private into a model prompt (open an app, make a note).
    case none
    /// Brings private content (a thread, a mailbox, the calendar, the clipboard) into the model's context.
    case readsPrivate = "reads_private"
    /// Puts something in front of another person: a message, a mail, an update to an invite.
    case sends
    /// Removes user data.
    case deletes
    /// Spends money.
    case pays
}

/// One typed input of a skill. Every value the router fills is a string or an integer taken from the request; nothing
/// is resolved yet (a recipient is the name as spoken, a time is the phrase as spoken). Code resolves them later.
public struct SkillField: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Words from the request, as spoken.
        case text
        case integer
        /// One of a fixed set of values.
        case choice([String])
    }

    public var name: String
    public var kind: Kind
    public var required: Bool
    /// One short line for the prompt.
    public var about: String
    /// Filled only by code from an earlier step's result in a chain (L4), never from the model's words: a mail's
    /// attachment is a path a `files.find` step found, so no model can name a file on disk. Left out of the single
    /// route's schema and Claude's tools, and refused by `SkillCall.decode`.
    public var fromStepOnly: Bool

    public init(_ name: String, _ kind: Kind, required: Bool = false, fromStepOnly: Bool = false, _ about: String) {
        self.name = name; self.kind = kind; self.required = required; self.fromStepOnly = fromStepOnly; self.about = about
    }

    /// A text field.
    public init(_ name: String, required: Bool = false, fromStepOnly: Bool = false, _ about: String) {
        self.init(name, .text, required: required, fromStepOnly: fromStepOnly, about)
    }
}

/// What a skill's result holds for a later step of a chain (L4). Code maps it into a later field by kind
/// (`ChainFit`); a skill with none ends in `done` and no step may use it.
public enum ResultKind: String, Sendable, Equatable, CaseIterable {
    /// Found files: `SkillData.candidates`, each `id` a path.
    case file
    /// A page or the clipboard: `SkillData.text`.
    case text
    /// Messages or a mail: `SkillData.turns`.
    case thread
    /// Lines (events, reminders, mails found, tabs): `SkillData.list`.
    case items
    /// Contacts: `SkillData.candidates`. No field takes one: a recipient is only ever what the user said.
    case people
}

/// One typed, deterministic operation run by code (plan section 3). The model only chooses a skill and fills its fields.
/// S1 adds decoding into an `Action` case, the guard by `consequence` and the executors on top of this table.
public struct SkillDefinition: Sendable, Equatable {
    /// Stable dotted name, `area.verb`. Fixtures, prompts and logs use it; never rename one.
    public var name: String
    public var fields: [SkillField]
    public var consequence: Consequence
    /// The apps the skill drives (for its Automation grant and the HUD line naming it). Empty: no app.
    public var apps: [String]
    /// One line for the router prompt.
    public var about: String
    /// What a later step of a chain can use from its result; nil when it only reports done.
    public var produces: ResultKind?
    /// Only as a step of a chain (L4), never a route of its own: `files.find` finds a file for a later step, and as a
    /// route it would take "find the folder called invoices" from `files.open`.
    public var stepOnly: Bool

    public init(_ name: String, _ consequence: Consequence, apps: [String] = [], _ about: String, produces: ResultKind? = nil,
                stepOnly: Bool = false, fields: [SkillField]) {
        self.name = name; self.consequence = consequence; self.apps = apps; self.about = about; self.produces = produces
        self.stepOnly = stepOnly; self.fields = fields
    }

    public func field(_ name: String) -> SkillField? { fields.first { $0.name == name } }
}

/// The skill catalog. A field name means the same thing, with the same kind, in every skill that has it, so the router
/// schema can list each field once.
///
/// Writing on the user's behalf is split between two calls, and these field names carry the split:
///
/// - `recipient` is the person as the user said it ("emily", "my boss", "mom"). The router copies it and never guesses
///   one the request does not name; code resolves it to a contact (C2) and asks when two match.
/// - `body` is the user's own words for the content, copied from the request with the instruction words ("tell sam",
///   "reply that") and filler removed, and otherwise unchanged: pronouns and tense stay as spoken. The router never
///   writes the message.
/// - `wording` says what `body` is. `literal`: the user dictated the exact text ("type…", "write exactly…", "saying
///   '…'"), which is sent as it is. `reported`: the user reported what to convey ("tell her…", "reply that…", "let him
///   know…", "ask whether…"), so the writer (a second call under `ComposeContract`) turns it into a message addressed to
///   the recipient: "I am disappointed with her approach" to Emily becomes "I'm disappointed with your approach".
///
/// The marker names what the speech is rather than what code does with it, because that is what a small model can tell
/// from the cue words, and it keeps a literal request from ever being rewritten.
public enum SkillCatalog {
    static let recipient = SkillField("recipient", required: true, "the person as the user said it; never guess one")
    static let optionalRecipient = SkillField("recipient", "the person as the user said it, if they named one")
    static let body = SkillField("body", required: true, "the user's own words for the content, without the instruction words")
    static let wording = SkillField("wording", .choice(["literal", "reported"]), required: true,
                                    "literal: exact text to send as it is; reported: words to turn into a message")
    static let when = SkillField("when", "the date or time as spoken")
    static let query = SkillField("query", required: true, "what to look for, as spoken")

    public static let all: [SkillDefinition] = [
        SkillDefinition("messages.send", .sends, apps: ["Messages"], "send a text message, or reply to a person in Messages",
                        fields: [recipient, body, wording]),
        SkillDefinition("messages.read_thread", .readsPrivate, apps: ["Messages"], "read recent text messages with a person, to answer about them", produces: .thread,
                        fields: [recipient, SkillField("count", .integer, "how many messages, if said"),
                                 SkillField("about", "the topic asked about, if any")]),
        SkillDefinition("messages.open_thread", .none, apps: ["Messages"], "show the conversation with a person",
                        fields: [recipient]),
        SkillDefinition("contacts.find", .readsPrivate, apps: ["Contacts"], "look up a person's contact card or number", produces: .people,
                        fields: [SkillField("name", required: true, "the person as spoken")]),
        SkillDefinition("mail.read_message", .readsPrivate, apps: ["Mail"], "read an email", produces: .thread,
                        fields: [SkillField("from", "the sender as spoken (\"hr\", \"sam\")"), SkillField("about", "subject words, if said")]),
        SkillDefinition("mail.search", .readsPrivate, apps: ["Mail"], "find emails", produces: .items,
                        fields: [query, SkillField("from", "the sender as spoken")]),
        SkillDefinition("mail.draft", .none, apps: ["Mail"], "write a new email to someone as an unsent draft",
                        fields: [recipient, SkillField("subject", "the subject, if said"), body, wording,
                                 SkillField("attachment", fromStepOnly: true, "a file an earlier step found")]),
        SkillDefinition("mail.draft_reply", .readsPrivate, apps: ["Mail"], "reply to an email the user received, as an unsent draft",
                        fields: [optionalRecipient, SkillField("about", "subject words, if said"), body, wording]),
        SkillDefinition("mail.send_draft", .sends, apps: ["Mail"], "send a draft email that already exists",
                        fields: [optionalRecipient]),
        SkillDefinition("calendar.list", .readsPrivate, apps: ["Calendar"], "list calendar events, or say whether the user is free at a time", produces: .items,
                        fields: [when]),
        SkillDefinition("calendar.create", .none, apps: ["Calendar"], "add an event or appointment to the user's own calendar",
                        fields: [SkillField("title", required: true, "the event as spoken"), when,
                                 SkillField("location", "where, if said")]),
        // An event with invitees notifies them when it moves, so a move is a send.
        SkillDefinition("calendar.move", .sends, apps: ["Calendar"], "move an existing event to a new time",
                        fields: [SkillField("event", required: true, "the event as spoken"),
                                 SkillField("to", required: true, "the new date or time as spoken")]),
        SkillDefinition("reminders.list", .readsPrivate, apps: ["Reminders"], "list reminders, or the items on a list (shopping, groceries)", produces: .items,
                        fields: [when, SkillField("list", "the list name, if said")]),
        SkillDefinition("reminders.create", .none, apps: ["Reminders"], "add a reminder or a to-do, or an item to a list (shopping, groceries)",
                        fields: [SkillField("title", required: true, "what to be reminded of"), when,
                                 SkillField("list", "the list name, if said")]),
        SkillDefinition("reminders.move", .none, apps: ["Reminders"], "change when a reminder is due",
                        fields: [SkillField("reminder", required: true, "the reminder as spoken"),
                                 SkillField("to", required: true, "the new date or time as spoken")]),
        SkillDefinition("reminders.complete", .none, apps: ["Reminders"], "mark a reminder or to-do done, or check it off",
                        fields: [SkillField("reminder", required: true, "the reminder as spoken")]),
        SkillDefinition("notes.create", .none, apps: ["Notes"], "make a new note in Notes",
                        fields: [SkillField("title", "the title, if said"), body, wording]),
        SkillDefinition("files.open", .none, apps: ["Finder"], "open a file or folder by name",
                        fields: [SkillField("name", required: true, "the file or folder as spoken"),
                                 SkillField("kind", .choice(["document", "folder", "any"]), "document, folder or any")]),
        SkillDefinition("files.find", .readsPrivate, "find a file without opening it, for a later step to use (the pdf I downloaded)",
                        produces: .file, stepOnly: true,
                        fields: [SkillField("name", "words of the file's name, if said"),
                                 SkillField("type", "the file type as spoken (pdf, image, spreadsheet), if said"),
                                 SkillField("folder", "the folder as spoken (downloads, desktop, documents), if said")]),
        SkillDefinition("browser.open", .none, "open a website", fields: [SkillField("url", required: true, "the site or address")]),
        SkillDefinition("browser.search", .none, "search the web, or one site",
                        fields: [query, SkillField("site", "the site to search on, if said")]),
        SkillDefinition("browser.tab_list", .readsPrivate, "list the open browser tabs", produces: .items, fields: []),
        SkillDefinition("browser.page_text", .readsPrivate, "read the page in front, to answer about it or summarize it", produces: .text,
                        fields: [SkillField("about", "the question asked about the page, if any")]),
        SkillDefinition("clipboard.read", .readsPrivate, "read what is on the clipboard", produces: .text, fields: []),
        SkillDefinition("clipboard.set", .none, "put given text on the clipboard",
                        fields: [SkillField("text", required: true, "the exact text")]),
        SkillDefinition("shortcuts.run", .none, apps: ["Shortcuts"], "run a Shortcut the user names",
                        fields: [SkillField("name", required: true, "the shortcut's name as spoken")]),
        SkillDefinition("app.open", .none, "open or switch to an app", fields: [SkillField("app", required: true, "the app name")]),
        SkillDefinition("app.quit", .none, "quit an app", fields: [SkillField("app", required: true, "the app name")]),
    ]

    public static func named(_ name: String) -> SkillDefinition? { all.first { $0.name == name } }

    /// Every field name in the catalog, once, in first-seen order, with its kind.
    public static var fieldUnion: [(name: String, kind: SkillField.Kind)] {
        var out: [(name: String, kind: SkillField.Kind)] = []
        for skill in all { for f in skill.fields where !out.contains(where: { $0.name == f.name }) { out.append((f.name, f.kind)) } }
        return out
    }
}
