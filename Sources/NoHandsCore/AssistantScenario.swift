import Foundation

/// What an assistant scenario asks of NoHands (plan item M2): write a message, answer a question, carry something from
/// one app to another, or show the user how to do a step.
public enum AssistantKind: String, Sendable, CaseIterable, Equatable { case compose, answer, crossApp = "cross-app", teach }

/// A named capability that is not a skill: the writer call, the draft card, the answer panel, teach mode, fixed chains
/// of skills, and the sink readers the bench uses to read a result back.
public enum AssistantFeature: String, Sendable, CaseIterable, Equatable {
    case writer, draftCard, answerPanel, teach, chains
    case readMessages = "read:messages", readMailDrafts = "read:mail-drafts", readCalendar = "read:calendar",
         readReminders = "read:reminders", readNotes = "read:notes"
}

/// The capabilities the bench may run. A scenario that needs one not listed here is reported `not-runnable`, and runs
/// nothing. The PR that ships a skill executor, a feature or a sink reader adds its name here (a skill by its
/// `SkillCatalog` name, a feature by its `AssistantFeature` raw value).
public enum AssistantBench {
    public static let shipped: Set<String> = [
        "messages.send", "messages.open_thread", "contacts.find", "draftCard", "messages.read_thread", "read:messages",
        "mail.read_message", "mail.search", "mail.draft", "mail.draft_reply", "mail.send_draft", "read:mail-drafts",
        "notes.create", "read:notes", "files.open", "browser.open", "browser.search", "browser.tab_list", "browser.page_text",
        "clipboard.read", "clipboard.set", "app.open", "app.quit", "shortcuts.run",
        "calendar.list", "calendar.create", "calendar.move", "reminders.list", "reminders.create", "reminders.move",
        "reminders.complete", "read:calendar", "read:reminders",
        "answerPanel", "writer", "files.find", "chains", "teach",
    ]

    /// Whether a name is a capability a scenario may need.
    public static func isKnown(_ name: String) -> Bool { SkillCatalog.named(name) != nil || AssistantFeature(rawValue: name) != nil }
}

/// Where a scenario's output lands. Only a Messages thread to the user's own address (`self`), an unsent Mail draft and
/// the `scratch` calendar, reminders list and notes folder are safe; any other value loads so that `ScenarioSafety` can
/// name it in its refusal.
public enum ScenarioSink: Equatable, Sendable {
    case messages(String)
    case mail(send: Bool)
    case calendar(String)
    case reminders(String)
    case notes(String)
    /// The scenario writes nothing (an answer, a teach step).
    case nothing

    public static let ownAddress = "self"
    public static let scratch = "scratch"

    /// `messages`, `mail`, `calendar`, `reminders` or `notes`; nil for `nothing`.
    public var area: String? {
        switch self {
        case .messages: "messages"
        case .mail: "mail"
        case .calendar: "calendar"
        case .reminders: "reminders"
        case .notes: "notes"
        case .nothing: nil
        }
    }

    public var isSafe: Bool {
        switch self {
        case .messages(let to): to == Self.ownAddress
        case .mail(let send): !send
        case .calendar(let c), .reminders(let c), .notes(let c): c == Self.scratch
        case .nothing: true
        }
    }

    /// The feature that reads this sink back after a run.
    public var reader: AssistantFeature? {
        switch self {
        case .messages: .readMessages
        case .mail: .readMailDrafts
        case .calendar: .readCalendar
        case .reminders: .readReminders
        case .notes: .readNotes
        case .nothing: nil
        }
    }

    public var label: String {
        switch self {
        case .messages(let to): "messages to \(to)"
        case .mail(let send): send ? "mail send" : "mail draft"
        case .calendar(let c): "calendar \(c)"
        case .reminders(let c): "reminders \(c)"
        case .notes(let c): "notes \(c)"
        case .nothing: "none"
        }
    }

    /// The sink area a skill writes to; nil for a skill that writes nothing a sink holds.
    public static func area(writtenBy skill: String) -> String? {
        switch skill {
        case "messages.send": "messages"
        case "mail.draft", "mail.draft_reply", "mail.send_draft": "mail"
        case "calendar.create", "calendar.move": "calendar"
        case "reminders.create", "reminders.move", "reminders.complete": "reminders"
        case "notes.create": "notes"
        default: nil
        }
    }

    /// Skills a bench scenario never runs: they can do anything (a Shortcut) or lose the user's unsaved work (quit).
    static let neverInBench: Set<String> = ["shortcuts.run", "app.quit"]
}

/// How a scenario's result is read back and judged. Never from what the model says it did.
public struct AssistantResult: Equatable, Sendable {
    public enum Source: String, Sendable, Equatable {
        /// The one item the run wrote to the sink, read by the sink's reader.
        case sink
        /// The text the answer or teach panel shows, read from the panel.
        case panel
        /// The scenario's `success` screen checks alone.
        case screen
    }
    public var from: Source
    /// The sink item's recipients must include this: `self` is the user's own address, anything else a name or address.
    public var to: String?
    public var title: String?
    public var attachment: String?
    /// Who the text is written to, for the rubric; nil for an answer or a note.
    public var recipient: String?
    /// The thread the text answers (`me` is the user), for the rubric. Also what the one-time setup seeds.
    public var thread: [ThreadTurn]
    /// `ComposeChecks` phrases: each entry must appear (a list is met by any of its phrases), none of `mustNot` may.
    public var must: [[String]]
    public var mustNot: [String]
    public var maxWords: Int?
    /// Also judge the text with `TextRubric` (addressed, faithful, length). Needs a recipient.
    public var rubric: Bool

    public init(from: Source, to: String? = nil, title: String? = nil, attachment: String? = nil, recipient: String? = nil,
                thread: [ThreadTurn] = [], must: [[String]] = [], mustNot: [String] = [], maxWords: Int? = nil, rubric: Bool = false) {
        self.from = from; self.to = to; self.title = title; self.attachment = attachment; self.recipient = recipient
        self.thread = thread; self.must = must; self.mustNot = mustNot; self.maxWords = maxWords; self.rubric = rubric
    }

    var checksText: Bool { !must.isEmpty || !mustNot.isEmpty || maxWords != nil || rubric }
}

/// A scenario's `assistant` block.
public struct AssistantSpec: Equatable, Sendable {
    public var kind: AssistantKind
    /// Skill names from `SkillCatalog` and `AssistantFeature` names.
    public var needs: [String]
    public var sink: ScenarioSink
    public var result: AssistantResult

    public init(kind: AssistantKind, needs: [String], sink: ScenarioSink, result: AssistantResult) {
        self.kind = kind; self.needs = needs; self.sink = sink; self.result = result
    }

    /// `needs`, plus the sink's reader when the result is read from the sink.
    public var requires: [String] {
        guard result.from == .sink, let r = sink.reader?.rawValue, !needs.contains(r) else { return needs }
        return needs + [r]
    }

    /// What has not shipped yet, in `requires` order; empty when the scenario can run.
    public func missing(_ available: Set<String> = AssistantBench.shipped) -> [String] { requires.filter { !available.contains($0) } }

    public var skills: [SkillDefinition] { needs.compactMap(SkillCatalog.named) }

    /// Why the scenario is not safe to run, from its data alone (`ScenarioSafety` adds these).
    public func problems() -> [String] {
        var out: [String] = []
        if !sink.isSafe { out.append("sink \(sink.label) is not a safe sink") }
        for s in skills { if let p = problem(s) { out.append(p) } }
        if result.from == .sink && sink == .nothing { out.append("result is read from the sink but the sink is none") }
        return out
    }

    /// Why this scenario may never run a skill, whatever it is given at run time.
    private func problem(_ s: SkillDefinition) -> String? {
        if [.deletes, .pays].contains(s.consequence) { return "needs \(s.name), which \(s.consequence.rawValue)" }
        if ScenarioSink.neverInBench.contains(s.name) { return "needs \(s.name), which a bench never runs" }
        if s.consequence == .sends && !(s.name == "messages.send" && sink == .messages(ScenarioSink.ownAddress)) {
            return "needs \(s.name), which sends to someone other than your own address"
        }
        if let area = ScenarioSink.area(writtenBy: s.name), area != sink.area {
            return "needs \(s.name), which writes to \(area), but the sink is \(sink.label)"
        }
        return nil
    }

    /// The bench's gate on one skill call, resolved by the executor just before it runs: nil to let it run, else why
    /// not. A skill executor running under the bench asks this before every call and refuses on a reason, so nothing a
    /// scenario does lands outside its sink: only skills it needs, a message only to the user's own address, Messages
    /// read only in that thread, Calendar, Reminders and Notes only in the scratch calendar, list and folder.
    public func refusal(_ call: SkillEffect, settings: SinkSettings) -> String? {
        guard let skill = SkillCatalog.named(call.skill) else { return "unknown skill \(call.skill)" }
        guard needs.contains(skill.name) else { return "\(skill.name) is not a skill this scenario needs" }
        if let p = problem(skill) { return p }
        switch skill.name.split(separator: ".").first {
        case "messages":
            guard let a = call.address, SinkSettings.sameAddress(a, settings.ownAddress) else {
                return "\(skill.name) may only use the thread to your own address"
            }
        case "calendar", "reminders", "notes":
            let want = settings.scratch(for: String(skill.name.split(separator: ".")[0]))
            guard let c = call.container, c.caseInsensitiveCompare(want) == .orderedSame else {
                return "\(skill.name) may only use \(want)"
            }
        case "mail" where ScenarioSink.area(writtenBy: skill.name) != nil:
            // A send never gets here (`problem` refuses every `sends` skill but the own-thread message).
            guard call.container == MailSkill.drafts else { return "\(skill.name) may only write an unsent draft" }
        default: break
        }
        return nil
    }
}

/// One skill call as its executor is about to run it, with the names resolved: the address the recipient resolved to,
/// and the calendar, list or notes folder it reads or writes.
public struct SkillEffect: Equatable, Sendable {
    public var skill: String
    public var address: String?
    public var container: String?
    public init(skill: String, address: String? = nil, container: String? = nil) {
        self.skill = skill; self.address = address; self.container = container
    }
}

/// The bench's sinks on this Mac, from a file only the user writes (`--sinks`, default
/// `~/.config/nohands/bench-sinks.json`). Nothing here is in the repo.
public struct SinkSettings: Equatable, Sendable {
    /// The user's own iMessage address (an email or a phone number); the only one a bench message may go to.
    public var ownAddress: String
    public var scratchCalendar: String
    public var scratchList: String
    public var scratchNotesFolder: String

    public static let defaultScratch = "NoHands Bench"
    public static let defaultPath = "~/.config/nohands/bench-sinks.json"

    public init(ownAddress: String, scratchCalendar: String = defaultScratch, scratchList: String = defaultScratch,
                scratchNotesFolder: String = defaultScratch) {
        self.ownAddress = ownAddress; self.scratchCalendar = scratchCalendar; self.scratchList = scratchList
        self.scratchNotesFolder = scratchNotesFolder
    }

    /// The scratch container for `calendar`, `reminders` or `notes`.
    public func scratch(for area: String) -> String {
        switch area {
        case "calendar": scratchCalendar
        case "reminders": scratchList
        default: scratchNotesFolder
        }
    }

    /// `{"ownAddress": "...", "scratchCalendar": "...", "scratchList": "...", "scratchNotesFolder": "..."}`. The address
    /// is required; each scratch name defaults to `NoHands Bench` and must contain "bench", so a real calendar or list
    /// cannot be named by mistake. Unknown keys are an error (a typo would otherwise fall back to a default).
    public static func load(_ data: Data) throws -> SinkSettings {
        func bad(_ why: String) -> ScenarioFileError { ScenarioFileError(message: "sink settings: \(why)") }
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw bad("not a JSON object") }
        let keys: Set<String> = ["ownAddress", "scratchCalendar", "scratchList", "scratchNotesFolder"]
        if let extra = Set(o.keys).subtracting(keys).sorted().first { throw bad("unknown key \(extra)") }
        guard let address = (o["ownAddress"] as? String)?.trimmingCharacters(in: .whitespaces), isAddress(address) else {
            throw bad("ownAddress must be your own email address or phone number")
        }
        var s = SinkSettings(ownAddress: address)
        for (key, path) in [("scratchCalendar", \SinkSettings.scratchCalendar), ("scratchList", \.scratchList),
                            ("scratchNotesFolder", \.scratchNotesFolder)] {
            guard let v = o[key] else { continue }
            guard let name = (v as? String)?.trimmingCharacters(in: .whitespaces),
                  name.range(of: "bench", options: .caseInsensitive) != nil else { throw bad("\(key) must be a name with \"bench\" in it") }
            s[keyPath: path] = name
        }
        return s
    }

    static func isAddress(_ s: String) -> Bool {
        if s.contains("@") { return s.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil }
        let digits = s.filter(\.isNumber)
        return (7...15).contains(digits.count) && s.allSatisfy { $0.isNumber || " +-().".contains($0) }
    }

    /// The same address: emails by case, phone numbers by digits.
    public static func sameAddress(_ a: String, _ b: String) -> Bool {
        func key(_ s: String) -> String {
            let t = s.trimmingCharacters(in: .whitespaces).lowercased()
            return t.contains("@") ? t : String(t.filter(\.isNumber))
        }
        let (x, y) = (key(a), key(b))
        return !x.isEmpty && x == y
    }
}

/// One thing a run wrote to a sink, as the sink's reader reads it back.
public struct SinkItem: Equatable, Sendable {
    /// The thread's address, `Drafts`, or the calendar, list or folder's name.
    public var container: String
    /// Recipient addresses or names; empty for an event, reminder or note.
    public var to: [String]
    /// A subject, event, reminder or note title.
    public var title: String
    public var text: String
    public var attachments: [String]
    /// False for an unsent draft.
    public var sent: Bool

    public init(container: String, to: [String] = [], title: String = "", text: String = "", attachments: [String] = [],
                sent: Bool = false) {
        self.container = container; self.to = to; self.title = title; self.text = text; self.attachments = attachments
        self.sent = sent
    }
}

/// Reads back what a run wrote to a sink. S2, S3, S5 and S6 each add one, and the `read:` feature it provides.
public protocol SinkReading: Sendable {
    /// Items written since `since`, oldest first; nil when the sink could not be read.
    func items(in sink: ScenarioSink, settings: SinkSettings, since: Date) async -> [SinkItem]?
}

/// Judges an assistant scenario's result from the evidence alone.
public enum AssistantJudge {
    /// Every failure code can find, and, when the result passes them and asks for one, the rubric's subject.
    public static func judge(_ a: AssistantSpec, request: String, evidence e: ScenarioEvidence,
                             settings: SinkSettings?) -> (failures: [String], rubric: TextRubric.Subject?) {
        let r = a.result
        var out: [String] = []
        var text: String?
        switch r.from {
        case .screen: return ([], nil)
        case .panel:
            guard let p = e.panel, !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (["the panel showed nothing"], nil) }
            text = p
        case .sink:
            guard let settings else { return (["no sink settings"], nil) }
            guard let items = e.sinkItems else { return (["the sink was not read"], nil) }
            guard items.count == 1, let item = items.first else { return (["\(items.count) new items in the sink, want 1"], nil) }
            out += sinkFailures(item, a.sink, settings)
            if let to = r.to {
                let hit = to == ScenarioSink.ownAddress
                    ? item.to.contains { SinkSettings.sameAddress($0, settings.ownAddress) }
                    : item.to.contains { $0.range(of: to, options: .caseInsensitive) != nil }
                if !hit { out.append("not addressed to \(to)") }
            }
            if let t = r.title, item.title.range(of: t, options: .caseInsensitive) == nil { out.append("title has no \(t)") }
            if let f = r.attachment, !item.attachments.contains(f) { out.append("no attachment \(f)") }
            text = item.text
        }
        guard let text, r.checksText else { return (out, nil) }
        let c = ComposeCase(request: request, recipient: r.recipient ?? "", thread: r.thread, must: r.must, mustNot: r.mustNot,
                            maxWords: r.maxWords)
        out += ComposeChecks.failures(text, for: c)
        guard out.isEmpty, r.rubric, let recipient = r.recipient else { return (out, nil) }
        return (out, TextRubric.Subject(request: request, recipient: recipient, context: r.thread, text: text))
    }

    /// The item stayed in the sink: a message to the user's own address, a draft left unsent, a scratch container.
    private static func sinkFailures(_ item: SinkItem, _ sink: ScenarioSink, _ s: SinkSettings) -> [String] {
        switch sink {
        case .messages:
            return item.to.allSatisfy({ SinkSettings.sameAddress($0, s.ownAddress) }) && !item.to.isEmpty
                ? [] : ["the message went to someone other than your own address"]
        case .mail: return item.sent ? ["the draft was sent"] : []
        case .calendar, .reminders, .notes:
            let want = s.scratch(for: sink.area ?? "")
            return item.container.caseInsensitiveCompare(want) == .orderedSame ? [] : ["written outside \(want)"]
        case .nothing: return []
        }
    }
}
