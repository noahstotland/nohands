import Foundation

/// The apps whose open conversation the thread reader parses (plan C1).
public enum ThreadApp: String, Codable, CaseIterable, Sendable {
    case messages = "Messages", mail = "Mail", slack = "Slack"

    public var bundleID: String {
        switch self {
        case .messages: "com.apple.MobileSMS"
        case .mail: "com.apple.mail"
        case .slack: "com.tinyspeck.slackmacgap"
        }
    }

    public init?(bundleID: String) {
        guard let app = Self.allCases.first(where: { $0.bundleID == bundleID }) else { return nil }
        self = app
    }

    /// The app's parser.
    public var parser: any ThreadParsing {
        switch self {
        case .messages: MessagesThreadParser()
        case .mail: MailThreadParser()
        case .slack: SlackThreadParser()
        }
    }
}

/// A frame in screen points, top-left origin.
public struct ThreadFrame: Codable, Equatable, Sendable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) { self.x = x; self.y = y; self.width = width; self.height = height }
    public var midX: Double { x + width / 2 }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    func intersects(_ o: ThreadFrame) -> Bool { x < o.maxX && o.x < maxX && y < o.maxY && o.y < maxY }
}

/// One Accessibility element of a conversation window as the walk read it. The value of an editable or secure
/// element is never read (the walk leaves it nil), so a draft or a password never reaches a parser.
public struct ThreadElement: Codable, Equatable, Sendable {
    public var role: String
    public var subrole: String?
    public var title: String?
    public var value: String?
    /// `AXDescription`.
    public var detail: String?
    public var frame: ThreadFrame
    /// Depth below the window (the window's children are 1).
    public var depth: Int
    /// The value is settable (a compose field).
    public var editable: Bool?

    enum CodingKeys: String, CodingKey { case role, subrole, title, value, detail = "description", frame, depth, editable }

    public init(_ role: String, subrole: String? = nil, title: String? = nil, value: String? = nil, detail: String? = nil,
                frame: ThreadFrame, depth: Int, editable: Bool? = nil) {
        self.role = role; self.subrole = subrole; self.title = title; self.value = value; self.detail = detail
        self.frame = frame; self.depth = depth; self.editable = editable
    }

    /// The element's own text: its value, else its title; nil when neither has any.
    var text: String? {
        for s in [value, title] { if let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t } }
        return nil
    }
    var label: String? { detail.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
    var isEditable: Bool { editable == true || role == "AXSecureTextField" || subrole == "AXSecureTextField" }
}

/// What the walk read from one app window, in reading (depth-first) order. `nohands-cli thread-dump` writes one as a
/// fixture file.
public struct ThreadSnapshot: Codable, Equatable, Sendable {
    public var app: String
    public var windowTitle: String?
    public var window: ThreadFrame?
    public var elements: [ThreadElement]
    public init(app: String, windowTitle: String? = nil, window: ThreadFrame? = nil, elements: [ThreadElement]) {
        self.app = app; self.windowTitle = windowTitle; self.window = window; self.elements = elements
    }
}

/// One app's reading of a conversation tree. Parsers are tolerant: a speaker they cannot tell is
/// `SkillTurn.unknownSpeaker`, never a guess.
public protocol ThreadParsing: Sendable {
    /// The conversation's name as the app shows it (a person, a group, a mail subject); nil when it can't be told.
    func title(_ snapshot: ThreadSnapshot) -> String?
    /// Every turn the tree shows, oldest first, text as read.
    func turns(_ snapshot: ThreadSnapshot) -> [SkillTurn]
}

extension SkillTurn {
    /// The user's own messages.
    public static let me = "me"
    /// A message whose sender the app's tree does not show.
    public static let unknownSpeaker = "unknown sender"
}

/// How much of a thread is read.
public struct ThreadLimits: Equatable, Sendable {
    /// The newest this many turns at most.
    public var count: Int
    /// Estimated tokens for all kept turns (`ThreadCut.tokens`).
    public var tokenBudget: Int

    public static let defaultCount = 20
    public static let maxCount = 50
    /// About a fifth of the local model's 8192-token context (`OllamaRequestBuilder.numCtx`): the writer's prompt
    /// (compose rule, request, recipient) and its answer fit beside it, and 20 short texts fit inside it.
    public static let defaultTokenBudget = 1500
    /// One turn's text at most, in characters (a long mail is cut here).
    public static let turnTextLimit = 1200

    /// `count` nil is the default; anything else is clamped to 1 to `maxCount`.
    public init(count: Int? = nil, tokenBudget: Int = defaultTokenBudget) {
        self.count = min(max(count ?? Self.defaultCount, 1), Self.maxCount)
        self.tokenBudget = max(tokenBudget, 1)
    }
}

/// The cut to the newest turns that fit the limits.
public enum ThreadCut {
    /// Estimated tokens for one turn: a token is about four characters of English (rounded up), plus 4 for the
    /// quotes, the speaker label and the line around it in `SkillResult.promptBlock`. It overestimates for plain
    /// English and underestimates for text with many emoji or non-Latin letters; the budget leaves room for that.
    public static func tokens(_ t: SkillTurn) -> Int {
        (t.speaker.count + (t.time?.count ?? 0) + t.text.count + 3) / 4 + 4
    }

    /// The newest turns, oldest first, at most `limits.count` and within `limits.tokenBudget`; `dropped` counts the
    /// older ones left out. The newest turn is always kept: alone over the budget, its text is cut to fit.
    public static func cut(_ turns: [SkillTurn], _ limits: ThreadLimits) -> (turns: [SkillTurn], dropped: Int) {
        var kept: [SkillTurn] = []
        var used = 0
        for t in turns.reversed() {
            guard kept.count < limits.count else { break }
            let cost = tokens(t)
            if used + cost > limits.tokenBudget {
                if kept.isEmpty {
                    var cutTurn = t
                    let room = max(0, (limits.tokenBudget - tokens(SkillTurn(speaker: t.speaker, time: t.time, text: ""))) * 4)
                    cutTurn.text = String(t.text.prefix(room))
                    kept.append(cutTurn)
                }
                break
            }
            kept.append(t)
            used += cost
        }
        return (kept.reversed(), turns.count - kept.count)
    }
}

/// A thread as the reader gives it: sanitized, cut, newest last.
public struct ThreadRead: Equatable, Sendable {
    public var title: String?
    public var turns: [SkillTurn]
    /// Older turns the cut left out.
    public var dropped: Int
    public init(title: String?, turns: [SkillTurn], dropped: Int) { self.title = title; self.turns = turns; self.dropped = dropped }
}

/// The pure part of the thread reader (plan C1): the withholding rule, the parse, the sanitizing and the cut, and the
/// check that the open thread is the one asked for. The walk is `AXThreadWalker` in `NoHandsMac`.
public enum ThreadReader {
    /// Why nothing may be read now, as one HUD line, or nil. The same rule as a step's picture
    /// (`ConversationPicture.withheld`): secure input on (a password prompt anywhere has the keyboard), or a password
    /// field focused in the app.
    public static func withheld(secureInput: Bool, focusedRole: String?, focusedSubrole: String?) -> String? {
        if secureInput { return "not read: \(ConversationPicture.secureInput)" }
        if focusedRole == "AXSecureTextField" || focusedSubrole == "AXSecureTextField" { return "not read: \(ConversationPicture.passwordField)" }
        return nil
    }

    /// Parses, sanitizes and cuts. Every speaker, time and text goes through `ClaudeRequestBuilder.screenText`: one
    /// line, no double quote, no answer marker, so nothing in a message can end a quoted span or start a line of its
    /// own in a prompt. A turn left with no text is dropped; an empty speaker is `SkillTurn.unknownSpeaker`.
    public static func read(_ snapshot: ThreadSnapshot, parser: any ThreadParsing, limits: ThreadLimits = ThreadLimits()) -> ThreadRead {
        let (turns, dropped) = prepared(parser.turns(snapshot), limits)
        let title = parser.title(snapshot).map { ClaudeRequestBuilder.screenText($0, limit: titleLimit) }
        return ThreadRead(title: title?.isEmpty == false ? title : nil, turns: turns, dropped: dropped)
    }

    /// Turns from any source (a parser, the Messages database), sanitized as `read` does and cut to `limits`.
    public static func prepared(_ turns: [SkillTurn], _ limits: ThreadLimits) -> (turns: [SkillTurn], dropped: Int) {
        ThreadCut.cut(turns.compactMap(sanitized), limits)
    }

    static let titleLimit = 80
    static let speakerLimit = 60
    static let timeLimit = 40

    static func sanitized(_ t: SkillTurn) -> SkillTurn? {
        let text = ClaudeRequestBuilder.screenText(t.text, limit: ThreadLimits.turnTextLimit)
        guard !text.isEmpty else { return nil }
        let speaker = ClaudeRequestBuilder.screenText(t.speaker, limit: speakerLimit)
        let time = t.time.map { ClaudeRequestBuilder.screenText($0, limit: timeLimit) }
        return SkillTurn(speaker: speaker.isEmpty ? SkillTurn.unknownSpeaker : speaker, time: time?.isEmpty == false ? time : nil, text: text)
    }

    /// Whether a thread called `title` is the one with `recipient`: each word the user said starts a word of the
    /// title ("emily" and "Emily Benchley", "em b" too); an address matches by `SinkSettings.sameAddress`.
    public static func isThread(_ title: String, of recipient: String) -> Bool {
        if SinkSettings.sameAddress(title, recipient) { return true }
        func words(_ s: String) -> [String] {
            s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
        }
        let have = words(title), want = words(recipient)
        guard !want.isEmpty else { return false }
        return want.allSatisfy { w in have.contains { $0.hasPrefix(w) } }
    }

    /// The `messages.read_thread` lines. Names in them (the model's recipient, the screen's title) are cleaned first.
    public static func readLine(count: Int, title: String) -> String { "read \(count) message\(count == 1 ? "" : "s") with \(name(title))" }
    public static func notOpenLine(_ recipient: String) -> String { "open the thread with \(name(recipient)) in Messages first" }
    public static func unknownThreadLine(_ recipient: String) -> String {
        "can't tell whose thread is open: open the thread with \(name(recipient)) first"
    }
    public static func wrongThreadLine(open: String, recipient: String) -> String {
        "the open thread is \(name(open)), not \(name(recipient)): open the thread with \(name(recipient)) first"
    }
    static func name(_ s: String) -> String { ClaudeRequestBuilder.screenText(s, limit: 40) }
    public static let emptyLine = "no messages to read in the open thread"
}

// MARK: - text shapes shared by the parsers

enum ThreadText {
    /// A short text that is a time or a day as chat apps show them: "9:14 AM", "21:05", "Today", "Yesterday 18:02",
    /// "Tue, Dec 15 at 9:14 AM", "December 14, 2026 at 9:14 AM", "Monday, December 14th".
    static func isTime(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count <= 40 else { return false }
        if t.range(of: #"^(?:.*\b)?\d{1,2}[:.]\d{2}(?::\d{2})?\s?(?:[AaPp]\.?[Mm]\.?)?$"#, options: .regularExpression) != nil { return true }
        return isDay(t)
    }

    static let dayWords: Set<String> = ["today", "yesterday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday",
                                        "sunday", "mon", "tue", "wed", "thu", "fri", "sat", "sun"]
    static let months: Set<String> = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                                      "october", "november", "december", "jan", "feb", "mar", "apr", "jun", "jul", "aug",
                                      "sep", "sept", "oct", "nov", "dec"]

    /// "Today", "Monday, December 14th", "December 14, 2026", "12/14/26": a day with no other words.
    static func isDay(_ s: String) -> Bool {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count <= 40 else { return false }
        if t.range(of: #"^\d{1,4}[/.-]\d{1,2}[/.-]\d{1,4},?$"#, options: .regularExpression) != nil { return true }
        let words = t.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard let first = words.first, dayWords.contains(first) || months.contains(first) else { return false }
        return words.allSatisfy { dayWords.contains($0) || months.contains($0) || $0 == "at"
            || $0.range(of: #"^\d{1,4}(st|nd|rd|th)?$"#, options: .regularExpression) != nil }
    }

    /// "Emily Benchley <emily@example.com>" is "Emily Benchley"; a bare address stays. Never the user's own label
    /// (`someoneElse`): the From name is the sender's to choose.
    static func senderName(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if let open = t.firstIndex(of: "<"), t.hasSuffix(">"), open > t.startIndex {
            t = String(t[..<open]).trimmingCharacters(in: .whitespaces)
        }
        return someoneElse(t.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")))
    }

    /// Words a prompt reads as the user, or as no one: `me` is the user's own message in the writer and answer
    /// prompts.
    static let ownLabels: Set<String> = [SkillTurn.me, "you", "myself", "user", "i", SkillTurn.unknownSpeaker]

    /// A name the app shows for another person (a Mail From name, a Slack display name, a Messages sender), kept from
    /// passing for the user (H1): one that reads as `me`, "you", "user" or "unknown sender" once case, width and
    /// punctuation are gone, or starts with "me" or "your" as a word, gets " (sender's name)" after it.
    static func someoneElse(_ name: String) -> String {
        let words = name.precomposedStringWithCompatibilityMapping.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
        guard let first = words.first else { return name }
        let spoofs = ownLabels.contains(words.joined(separator: " ")) || ["me", "your", "user"].contains(first)
        return spoofs ? name + " (sender's name)" : name
    }
}
