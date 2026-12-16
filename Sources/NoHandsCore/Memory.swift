import Foundation

/// Local memory (plan S9): what the user told NoHands about the people they write to, and how they want mail signed.
/// Small and typed on purpose: a person the user calls something ("my boss" is Dana Whitfield), the handle and the
/// service they prefer for a person, and one sign-off. Free text never enters a prompt from here.
///
/// The rule: nothing is kept that the user did not say or confirm. A `MemoryEdit` has no public initializer: one comes
/// only from `MemoryCommand.parse` (a phrase the user spoke, matched on-device with no model) or `MemoryOffer` (the
/// user's spoken answer to "who is your boss?", or "remember that" after they picked a contact). No model reply,
/// skill result or decoded action is ever one.
public struct MemoryBook: Equatable, Sendable {
    /// What the user calls someone, and the contact's name as they said it or chose it.
    public struct Person: Equatable, Sendable {
        public var called: String
        public var name: String
    }
    /// "Sam's work email": the handle kind and the label words a contact's handle must carry.
    public struct Handle: Equatable, Sendable {
        public var person: String
        public var kind: SkillHandle.Kind
        public var label: String
    }
    /// "Texts for Emily": the service a message to this person goes by when the user names none.
    public struct Service: Equatable, Sendable {
        public var person: String
        public var service: RecipientService
    }

    public var people: [Person] = []
    public var handles: [Handle] = []
    public var services: [Service] = []
    /// The line a composed or dictated email ends with.
    public var signOff: String?

    public init() {}

    /// Entries of each kind at most; the oldest go first. Words in one entry at most `maxWords`, letters at most `maxText`.
    public static let maxEntries = 100
    static let maxWords = 5
    static let maxText = 60

    public var isEmpty: Bool { people.isEmpty && handles.isEmpty && services.isEmpty && signOff == nil }

    // MARK: Reading

    /// The contact name the spoken words stand for ("my boss" to "Dana Whitfield"), or nil when nothing was said about them.
    public func name(for spoken: String) -> String? {
        let said = Self.key(spoken)
        guard !said.isEmpty else { return nil }
        return people.last { Self.key($0.called) == said }?.name
    }

    /// Whether an entry about `person` is about the one the user meant by `spoken`: the same words, or one stands for
    /// the other ("my boss" and "Dana Whitfield").
    func same(_ person: String, _ spoken: String) -> Bool {
        let a: Set = [Self.key(person), Self.key(name(for: person) ?? "")], b: Set = [Self.key(spoken), Self.key(name(for: spoken) ?? "")]
        return !a.intersection(b).subtracting([[]]).isEmpty
    }

    /// The handles of a contact the user named with `spoken`, narrowed by a handle preference: the other handles of the
    /// preferred kind are dropped when one carries the preferred label. Unchanged when no preference applies or no handle fits.
    public func preferredHandles(_ handles: [SkillHandle], spoken: String, label: String) -> [SkillHandle] {
        guard let pref = self.handles.last(where: { same($0.person, spoken) || same($0.person, label) }) else { return handles }
        let want = Self.key(pref.label)
        let fits = handles.filter { $0.kind == pref.kind && Set(Self.key(Self.labelWords($0.label ?? ""))).isSuperset(of: want) }
        guard !fits.isEmpty else { return handles }
        return handles.filter { $0.kind != pref.kind } + fits
    }

    /// The service the user prefers for the person `spoken` names, if they said one.
    public func service(for spoken: String) -> RecipientService? {
        services.last { same($0.person, spoken) }?.service
    }

    static let serviceWords: Set<String> = ["text", "texts", "texting", "message", "messages", "imessage", "sms", "email",
                                            "emails", "mail", "e-mail", "emailing"]

    /// The send in the service the user prefers for its recipient (`messages.send` and `mail.draft` swap), when the
    /// request itself named no service ("tell Emily I'm late", not "text Emily"). Anything else is unchanged.
    public func preferringService(_ call: SkillCall, said: String) -> SkillCall {
        let pairs = ["messages.send": "mail.draft", "mail.draft": "messages.send"]
        guard let other = pairs[call.name], let recipient = call.text("recipient"), let want = service(for: recipient),
              RecipientService(skill: call.name) != want,
              !CommandGrammar.normalize(said).contains(where: { Self.serviceWords.contains($0) }) else { return call }
        var fields = call.fields
        if other == "messages.send" { fields["subject"] = nil }
        return SkillCall(name: other, fields: fields)
    }

    /// Text for a Mail skill ends with the sign-off, unless its last line already says it. Other skills are unchanged.
    public func signed(_ text: String, skill: String) -> String {
        guard skill.hasPrefix("mail."), let signOff, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let last = trimmed.split(separator: "\n").last.map(String.init) ?? ""
        if Self.key(last).suffix(Self.key(signOff).count) == ArraySlice(Self.key(signOff)) { return text }
        return trimmed + "\n\n" + signOff
    }

    /// The entries as a prompt carries them (the Claude conversation, D5): one short line each, every value cleared
    /// like screen text. Only these lines leave the Mac, and only to the configured backend.
    public var promptLines: [String] {
        func t(_ s: String) -> String { "\"" + ClaudeRequestBuilder.screenText(s, limit: Self.maxText) + "\"" }
        var lines = people.map { "\(t($0.called)) is the contact \(t($0.name))" }
        lines += services.map { "for \(t($0.person)) use \($0.service == .mail ? "email" : "Messages")" }
        lines += handles.map { "for \(t($0.person)) use the \(t($0.label)) \($0.kind == .email ? "email" : "phone number")" }
        if let signOff { lines.append("sign emails \(t(signOff))") }
        return Array(lines.suffix(40))
    }

    /// The entries for the answer panel, one per line.
    public var listing: String {
        var lines = people.map { "\($0.called): \($0.name)" }
        lines += services.map { "\($0.person): \($0.service == .mail ? "email" : "texts")" }
        lines += handles.map { "\($0.person): \($0.label) \($0.kind == .email ? "email" : "number")" }
        if let signOff { lines.append("email sign-off: \(signOff)") }
        return lines.map { ClaudeRequestBuilder.sanitize($0, limit: 2 * Self.maxText) }.joined(separator: "\n")
    }

    // MARK: Changing

    /// The book with the edit kept, replacing an entry with the same key.
    public func applying(_ edit: MemoryEdit) -> MemoryBook {
        var book = self
        switch edit.what {
        case .person(let called, let name):
            book.people.removeAll { Self.key($0.called) == Self.key(called) }
            book.people.append(Person(called: called, name: name))
        case .handle(let person, let kind, let label):
            book.handles.removeAll { Self.key($0.person) == Self.key(person) && $0.kind == kind }
            book.handles.append(Handle(person: person, kind: kind, label: label))
        case .service(let person, let service):
            book.services.removeAll { Self.key($0.person) == Self.key(person) }
            book.services.append(Service(person: person, service: service))
        case .signOff(let text):
            book.signOff = text
        }
        return book.capped()
    }

    /// The book without the entry the edit made (for "forget that"); nil when it is no longer there.
    public func undoing(_ edit: MemoryEdit) -> MemoryBook? {
        var book = self
        switch edit.what {
        case .person(let called, let name): book.people.removeAll { $0 == Person(called: called, name: name) }
        case .handle(let person, let kind, let label): book.handles.removeAll { $0 == Handle(person: person, kind: kind, label: label) }
        case .service(let person, let service): book.services.removeAll { $0 == Service(person: person, service: service) }
        case .signOff(let text): if book.signOff == text { book.signOff = nil }
        }
        return book == self ? nil : book
    }

    /// The book without every entry about `subject` ("my boss", "Emily", "my sign-off"), and how many went.
    public func forgetting(_ subject: String) -> (book: MemoryBook, removed: Int) {
        let words = Self.key(subject)
        var book = self
        if words.contains("sign") || words.contains("signoff") || words.contains("signature") {
            book.signOff = nil
        } else {
            // "Emily" forgets "em is Emily Chen" too: every word said is a word of the entry's name.
            func about(_ person: String) -> Bool {
                same(person, subject) || (!words.isEmpty && Set(Self.key(name(for: person) ?? person)).isSuperset(of: words))
            }
            book.people.removeAll { about($0.called) || about($0.name) }
            book.handles.removeAll { about($0.person) }
            book.services.removeAll { about($0.person) }
        }
        let removed = people.count + handles.count + services.count + (signOff == nil ? 0 : 1)
            - book.people.count - book.handles.count - book.services.count - (book.signOff == nil ? 0 : 1)
        return (book, removed)
    }

    private func capped() -> MemoryBook {
        var book = self
        book.people = Array(people.suffix(Self.maxEntries))
        book.handles = Array(handles.suffix(Self.maxEntries))
        book.services = Array(services.suffix(Self.maxEntries))
        return book
    }

    // MARK: The file

    /// The file's contents. Missing keys are empty; an entry that is not the right shape, or holds text no spoken phrase
    /// could, is left out. `problem` is set (and the book empty) when the bytes are not a JSON object.
    public static func decode(_ data: Data?) -> (book: MemoryBook, problem: String?) {
        guard let data, !data.isEmpty else { return (MemoryBook(), nil) }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return (MemoryBook(), "memory.json is not a JSON object")
        }
        func list(_ key: String) -> [[String: String]] {
            ((root[key] as? [Any]) ?? []).compactMap { ($0 as? [String: Any])?.compactMapValues { $0 as? String } }
        }
        var book = MemoryBook()
        book.people = list("people").compactMap { e in
            guard let c = e["called"].flatMap(clean), let n = e["name"].flatMap(clean) else { return nil }
            return Person(called: c, name: n)
        }
        book.handles = list("handles").compactMap { e in
            guard let p = e["person"].flatMap(clean), let k = e["kind"].flatMap(SkillHandle.Kind.init(rawValue:)),
                  let l = e["label"].flatMap(clean) else { return nil }
            return Handle(person: p, kind: k, label: l)
        }
        book.services = list("services").compactMap { e in
            guard let p = e["person"].flatMap(clean), let s = e["service"].flatMap(RecipientService.init(rawValue:)) else { return nil }
            return Service(person: p, service: s)
        }
        book.signOff = (root["signOff"] as? String).flatMap(clean)
        return (book.capped(), nil)
    }

    /// Pretty, sorted JSON the user can read and edit.
    public func encoded() throws -> Data {
        var root: [String: Any] = [
            "people": people.map { ["called": $0.called, "name": $0.name] },
            "handles": handles.map { ["person": $0.person, "kind": $0.kind.rawValue, "label": $0.label] },
            "services": services.map { ["person": $0.person, "service": $0.service.rawValue] },
        ]
        if let signOff { root["signOff"] = signOff }
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) + Data("\n".utf8)
    }

    // MARK: Words

    /// What two entries are compared by: lowercase ASCII words, accents folded, a possessive dropped.
    static func key(_ s: String) -> [String] { ContactMatch.words(s, possessive: true) }

    /// Spoken words fit for an entry: letters, spaces, apostrophes and hyphens, at most `maxWords` words and `maxText`
    /// letters, with at least one letter. Nil otherwise.
    static func clean(_ s: String) -> String? {
        let words = s.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty, words.count <= maxWords, s.count <= maxText,
              s.allSatisfy({ $0.isLetter || $0.isWhitespace || "'’-.".contains($0) }), s.contains(where: \.isLetter)
        else { return nil }
        return words.joined(separator: " ")
    }

    /// A handle label as Contacts gives it ("iPhone", "_$!<Work>!$_" localized to "work") in comparable words; "cell" is "mobile".
    static func labelWords(_ label: String) -> String {
        key(label).map { $0 == "cell" ? "mobile" : $0 }.joined(separator: " ")
    }
}

/// One change to memory. No public initializer: only `MemoryCommand.parse` (what the user said) and `MemoryOffer`
/// (what the user answered or chose) make one.
public struct MemoryEdit: Equatable, Sendable {
    public enum What: Equatable, Sendable {
        case person(called: String, name: String)
        case handle(person: String, kind: SkillHandle.Kind, label: String)
        case service(person: String, RecipientService)
        case signOff(String)
    }
    public let what: What
    init(_ what: What) { self.what = what }

    /// The row's line once kept.
    public var keptLine: String {
        switch what {
        case .person(let called, let name): "remembered: \(called) is \(name)"
        case .handle(let person, let kind, let label): "remembered: \(label) \(kind == .email ? "email" : "number") for \(person)"
        case .service(let person, let service): "remembered: \(service == .mail ? "email" : "texts") for \(person)"
        case .signOff(let text): "remembered: sign emails \(text)"
        }
    }
}

/// The memory phrases (plan S9), matched on-device before the grammar, never by a model. A phrase that starts like one
/// but does not fit ("remember to call mom") is not one: it goes on to the grammar and the router as before.
public enum MemoryCommand: Equatable, Sendable {
    case remember(MemoryEdit)
    /// "remember that": keep the contact the user just chose (`MemoryOffer.choice`).
    case rememberChoice
    /// "forget that": the last thing remembered.
    case forgetLast
    /// "forget my boss", "forget everything about Emily".
    case forget(String)
    /// "what do you remember": the entries on the answer panel.
    case list
    /// "forget everything": waits for a spoken yes.
    case forgetAll

    static let pronouns: Set<String> = ["it", "this", "them", "him", "her", "that", "about", "me", "you", "all", "everything",
                                        "the", "my", "a", "what", "who"]
    /// What a name or a relation must not be: a time ("the meeting is tomorrow") or a secret ("my pin is …").
    static let notNames: Set<String> = ["at", "on", "in", "today", "tomorrow", "tonight", "yesterday", "next", "this", "over",
                                        "done", "cancelled", "canceled", "late", "here", "there", "not", "no"]
    static let secrets: Set<String> = ["password", "passcode", "pin", "code", "card", "account", "ssn", "social", "security", "key"]
    static let services: [String: RecipientService] = [
        "texts": .messages, "text": .messages, "texting": .messages, "messages": .messages, "imessage": .messages,
        "imessages": .messages, "email": .mail, "emails": .mail, "mail": .mail, "emailing": .mail,
    ]

    public static func parse(_ transcript: String) -> MemoryCommand? {
        // Words as said (for the case of a name) and lowercased (to match), punctuation dropped, apostrophes kept.
        let said = transcript.filter { !".,!?;:\"“”".contains($0) }.split(whereSeparator: \.isWhitespace).map(String.init)
        var raw = said, low = said.map { $0.lowercased().replacingOccurrences(of: "’", with: "'") }
        while low.first == "please" || low.first == "nohands" { raw.removeFirst(); low.removeFirst() }
        if low.last == "please" { raw.removeLast(); low.removeLast() }
        let all = low.joined(separator: " ")
        switch all {
        case "what do you remember", "what do you remember about me", "show me what you remember", "what have you remembered":
            return .list
        case "forget everything", "forget everything you remember", "forget all of it": return .forgetAll
        case "forget that": return .forgetLast
        case "remember that", "remember this", "remember that one", "remember that choice": return .rememberChoice
        default: break
        }
        if low.first == "forget" {
            var rest = Array(raw.dropFirst()), lowRest = Array(low.dropFirst())
            for lead in [["everything", "about"], ["all", "about"], ["about"]] where lowRest.starts(with: lead) {
                rest.removeFirst(lead.count); lowRest.removeFirst(lead.count); break
            }
            guard !lowRest.isEmpty, lowRest.count <= MemoryBook.maxWords, !pronouns.contains(lowRest.joined(separator: " ")),
                  !(lowRest.count == 1 && pronouns.contains(lowRest[0])),
                  // Saved routes have their own two phrases; any other "forget … route" is left to the model as before.
                  !lowRest.contains(where: { $0 == "route" || $0 == "routes" }) else { return nil }
            return MemoryBook.clean(rest.joined(separator: " ")).map { .forget($0) }
        }
        return remembering(raw, low).map { .remember($0) }
    }

    /// The "remember …" and "always …" phrases that state a fact.
    private static func remembering(_ raw: [String], _ low: [String]) -> MemoryEdit? {
        var raw = raw, low = low
        let always = low.first == "always"
        if low.starts(with: ["remember", "that"]) { raw.removeFirst(2); low.removeFirst(2) }
        else if low.first == "remember" || always { raw.removeFirst(); low.removeFirst() }
        else { return nil }
        func text(_ r: Range<Int>) -> String? { r.isEmpty ? nil : MemoryBook.clean(named(raw[r])) }

        // Sign-off: "(always) sign my emails (as|with) Noah", "(remember) to sign my emails Noah", "I sign my emails Noah".
        var i = 0
        if low.first == "to" || low.first == "i" { i = 1 }
        if low.count > i + 2, low[i] == "sign", ["my", "off"].contains(low[i + 1]) {
            var j = i + 1
            if low[j] == "my" { j += 1; guard j < low.count, ["emails", "email", "mail", "mails"].contains(low[j]) else { return nil } }
            j += 1
            if j < low.count, low[j] == "off" { j += 1 }
            if j < low.count, ["as", "with"].contains(low[j]) { j += 1 }
            // The sign-off keeps the case it was said in ("Noah", "Best, Noah" arrives as "Best Noah").
            guard j < low.count, let s = MemoryBook.clean(raw[j...].joined(separator: " ")) else { return nil }
            return MemoryEdit(.signOff(s))
        }
        // Service: "I prefer texts for Emily", "always text Emily", "always email Sam".
        if low.starts(with: ["i", "prefer"]), low.count >= 5, let s = services[low[2]], low[3] == "for" {
            return person(raw[4...], low[4...]).map { MemoryEdit(.service(person: $0, s)) }
        }
        if always, low.count >= 2, low.count <= 4, let s = ["text": RecipientService.messages, "message": .messages, "email": .mail][low[0]] {
            return person(raw[1...], low[1...]).map { MemoryEdit(.service(person: $0, s)) }
        }
        // Handle: "I prefer Sam's work email", "I use Sam's mobile", "use Sam's home number".
        let lead = low.starts(with: ["i", "prefer"]) || low.starts(with: ["i", "use"]) ? 2 : (low.first == "use" ? 1 : 0)
        if lead > 0, let owner = (lead..<low.count).first(where: { low[$0].hasSuffix("'s") }) {
            var tail = Array(low[(owner + 1)...])
            var kind: SkillHandle.Kind = .phone
            if let last = tail.last, ["email", "address"].contains(last) {
                kind = .email; tail.removeLast()
                if tail.last == "email" { tail.removeLast() }
            } else if let last = tail.last, ["number", "phone"].contains(last) {
                tail.removeLast()
                if tail.last == "phone" { tail.removeLast() }
            }
            guard tail.count == 1 else { return nil }
            let label = tail[0] == "cell" ? "mobile" : tail[0]
            var who = Array(raw[lead...owner])
            who[who.count - 1] = String(who[who.count - 1].dropLast(2))
            guard kind == .email || ["mobile", "iphone", "home", "work", "main", "other"].contains(label),
                  let l = MemoryBook.clean(label), nameFits(who.map { $0.lowercased() }), let p = MemoryBook.clean(named(who[...]))
            else { return nil }
            return MemoryEdit(.handle(person: p, kind: kind, label: l))
        }
        // People: "my boss is Dana Whitfield", "the landlord is Bob Stone", "em is short for Emily Chen", "em means
        // Emily Chen", "Dana Whitfield is my boss".
        if let isAt = low.firstIndex(of: "is") ?? low.firstIndex(of: "means") {
            var nameStart = isAt + 1
            if low[isAt] == "is", low.count > isAt + 2, low[isAt + 1] == "short", low[isAt + 2] == "for" { nameStart = isAt + 3 }
            guard isAt > 0, nameStart < low.count else { return nil }
            let lhs = Array(low[..<isAt]), rhs = Array(low[nameStart...])
            // "Dana Whitfield is my boss": the name first.
            if nameStart == isAt + 1, low[isAt] == "is", ["my", "the"].contains(rhs[0]) {
                guard relationFits(rhs), nameFits(lhs), let n = text(0..<isAt), let c = MemoryBook.clean(rhs.joined(separator: " "))
                else { return nil }
                return MemoryEdit(.person(called: c, name: n))
            }
            // A one-word nickname needs "is short for" or "means": "tomorrow is Friday" is not about a person.
            if lhs.count == 1, nameStart == isAt + 1, low[isAt] == "is" { return nil }
            guard ["my", "the"].contains(lhs[0]) || lhs.count == 1, relationFits(lhs), nameFits(rhs),
                  let c = MemoryBook.clean(lhs.joined(separator: " ")), let n = text(nameStart..<low.count) else { return nil }
            return MemoryEdit(.person(called: c, name: n))
        }
        return nil
    }

    private static func person(_ raw: ArraySlice<String>, _ low: ArraySlice<String>) -> String? {
        guard nameFits(Array(low)) || relationFits(Array(low)) else { return nil }
        return MemoryBook.clean(named(raw))
    }

    /// "my boss", "the landlord", "em": up to three words after "my" or "the", letters only, nothing secret.
    static func relationFits(_ words: [String]) -> Bool {
        guard !words.isEmpty, words.count <= 4, words.allSatisfy({ w in w.allSatisfy { $0.isLetter || $0 == "'" } }) else { return false }
        if words.count > 1, !["my", "the"].contains(words[0]) { return false }
        return !words.contains { secrets.contains($0) } && !pronouns.contains(words.last!)
    }

    /// A person's name: one to `maxWords` words of letters, not a time or an empty word.
    static func nameFits(_ words: [String]) -> Bool {
        !words.isEmpty && words.count <= MemoryBook.maxWords && !words.contains { notNames.contains($0) || secrets.contains($0) }
            && words.allSatisfy { w in w.contains(where: \.isLetter) && w.allSatisfy { $0.isLetter || "'-".contains($0) } }
    }

    /// Words as a name is shown: kept as said, or capitalized when the recognizer gave them all in lowercase.
    static func named(_ words: ArraySlice<String>) -> String {
        let s = words.joined(separator: " ")
        if let first = words.first?.lowercased(), ["my", "the"].contains(first) { return s.lowercased() }
        return s == s.lowercased() ? words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ") : s
    }
}

/// What the user confirmed in the middle of a send (plan S9): the answer to "who is your boss?", or the contact they
/// picked from "which one?", followed by "remember that".
public enum MemoryOffer {
    /// Recipient words that are a relation ("my boss", "the landlord"): NoHands may ask who that is when no contact
    /// matches. Nil for a name.
    public static func relation(_ words: String) -> String? {
        let low = CommandGrammar.normalize(words)
        guard low.count >= 2, ["my", "the"].contains(low[0]), MemoryCommand.relationFits(low) else { return nil }
        return low.joined(separator: " ")
    }

    /// The question for a relation: "who is your boss?". It says the answer is kept.
    public static func question(_ relation: String) -> String {
        let words = relation.split(separator: " ")
        let shown = ClaudeRequestBuilder.screenText((words.first == "my" ? ["your"] + words.dropFirst() : words[...]).joined(separator: " "), limit: 40)
        return "who is \(shown)? I'll remember"
    }

    /// The user answered the question about `relation` and the answer resolved to the contact `name`.
    public static func answered(_ relation: String, name: String) -> MemoryEdit? {
        guard let c = MemoryBook.clean(relation), let n = MemoryBook.clean(name) else { return nil }
        return MemoryEdit(.person(called: c, name: n))
    }

    /// The user said `said` and chose the contact `name` from a question: kept only if they then say "remember that".
    public static func choice(said: String, name: String) -> MemoryEdit? {
        guard MemoryBook.key(said) != MemoryBook.key(name), let c = MemoryBook.clean(said), let n = MemoryBook.clean(name) else { return nil }
        return MemoryEdit(.person(called: c, name: n))
    }
}

/// What a memory phrase does to the book (pure, so the pipeline only reads and writes the file).
public struct MemoryStep: Equatable, Sendable {
    /// The book to write; nil when nothing changes.
    public var book: MemoryBook?
    /// The row's line.
    public var line: String
    /// Text for the answer panel ("what do you remember").
    public var panel: String?
    /// "forget everything": run `forgetAll` only after a spoken yes.
    public var needsYes = false
    /// The edit kept, for a later "forget that".
    public var kept: MemoryEdit?

    public init(book: MemoryBook? = nil, line: String, panel: String? = nil, needsYes: Bool = false, kept: MemoryEdit? = nil) {
        self.book = book; self.line = line; self.panel = panel; self.needsYes = needsYes; self.kept = kept
    }

    public static let panelTitle = "What NoHands remembers"
    public static let nothingLine = "nothing remembered yet"
    public static let forgotAllLine = "forgot everything"
    public static let askAllLine = "forget everything NoHands remembers? say yes"

    public static func plan(_ command: MemoryCommand, book: MemoryBook, lastKept: MemoryEdit?, offered: MemoryEdit?) -> MemoryStep {
        switch command {
        case .remember(let edit):
            return MemoryStep(book: book.applying(edit), line: edit.keptLine, kept: edit)
        case .rememberChoice:
            guard let offered else { return MemoryStep(line: "nothing to remember: say remember that my boss is, and a name") }
            return MemoryStep(book: book.applying(offered), line: offered.keptLine, kept: offered)
        case .forgetLast:
            guard let lastKept, let next = book.undoing(lastKept) else { return MemoryStep(line: "nothing to forget") }
            return MemoryStep(book: next, line: "forgot that")
        case .forget(let subject):
            let (next, removed) = book.forgetting(subject)
            let shown = ClaudeRequestBuilder.screenText(subject, limit: 40)
            return removed == 0 ? MemoryStep(line: "nothing remembered about \(shown)")
                : MemoryStep(book: next, line: "forgot \(shown)")
        case .list:
            return book.isEmpty ? MemoryStep(line: nothingLine) : MemoryStep(line: "", panel: book.listing)
        case .forgetAll:
            return book.isEmpty ? MemoryStep(line: nothingLine) : MemoryStep(book: MemoryBook(), line: askAllLine, needsYes: true)
        }
    }
}
