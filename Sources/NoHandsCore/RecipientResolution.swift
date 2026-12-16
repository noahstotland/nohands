import Foundation

/// Where a message goes: what kind of handle the skill can take.
public enum RecipientService: String, Equatable, Sendable {
    /// A phone number or an iMessage address (an email), as `MessagesSkill.handle` accepts it.
    case messages
    /// An email address.
    case mail

    /// From the skill name: `messages.*` or `mail.*`; nil for any other skill.
    public init?(skill: String) {
        guard let area = skill.split(separator: ".").first, let s = RecipientService(rawValue: String(area)) else { return nil }
        self = s
    }

    /// The handle as the skill takes it (`+15550100199`, `emily@example.com`), or nil when this service cannot use it.
    public func address(_ handle: SkillHandle) -> String? {
        guard self == .messages || handle.kind == .email else { return nil }
        return MessagesSkill.handle(handle.value)
    }
}

/// The recipient the user named, settled: one contact and one handle. `address` is exactly what the `recipient` field
/// of `messages.send` (S2) accepts: one handle as text, never a name.
public struct ResolvedRecipient: Equatable, Sendable {
    /// Nil when the user said the number or address itself.
    public let contact: SkillCandidate?
    public let address: String

    /// The call with its `recipient` words replaced by the handle.
    public func apply(to call: SkillCall) -> SkillCall { call.replacing("recipient", with: address) }
}

/// What recipient resolution decided.
public enum RecipientOutcome: Equatable, Sendable {
    case resolved(ResolvedRecipient)
    /// Ask the user, then pass the spoken answer to `RecipientQuestion.reply`.
    case ask(RecipientQuestion)
    /// No contact fits, or the one named has no handle the service takes; the line says what to say instead.
    case notFound(String)

    /// As a skill result for the HUD and the next prompt: a choice or a failure; nil when resolved.
    public var result: SkillResult? {
        switch self {
        case .resolved: nil
        case .ask(let q): .needsChoice(q.line, options: q.options)
        case .notFound(let line): .failed(line)
        }
    }
}

/// A question about the recipient: one short line with its options, in the shape `SkillResult.needsChoice` carries.
public struct RecipientQuestion: Equatable, Sendable {
    public let line: String
    /// Contacts, or one contact's handles (each option then holds the one handle it stands for).
    public let options: [SkillCandidate]
    public let service: RecipientService
    /// A read's question: the answer picks a contact, never one of its handles.
    public var contactOnly = false

    public enum Reply: Equatable, Sendable {
        /// The answer picked an option: resolved, or a question about that contact's handles.
        case outcome(RecipientOutcome)
        case cancel
        /// Not an answer to this question: ask again.
        case retry
    }

    static let fillers: Set<String> = ["the", "one", "her", "his", "their", "them", "to", "please", "just", "i", "mean", "meant"]
    static let refusals: Set<String> = ["no", "cancel", "neither", "none", "nobody", "no one", "never mind", "neither of them"]

    /// The spoken answer: a stop or "no" cancels; "yes" takes a lone option; "the first one", "second", "number 2" or
    /// "last" picks by position; otherwise words that all match one option's name ("Emily Chen", "Chen", "her work
    /// email", "mobile") pick it. Anything that fits no option, or two, asks again.
    public func reply(_ transcript: String) -> Reply {
        if StopWords.isStop(transcript) { return .cancel }
        let all = CommandGrammar.normalize(transcript)
        if Self.refusals.contains(all.joined(separator: " ")) { return .cancel }
        if options.count == 1, ConfirmAnswer.isYes(transcript) { return pick(0) }
        if let ordinal = OrdinalTarget.parse(all.joined(separator: " ")) {
            switch ordinal.position {
            case .last: return pick(options.count - 1)
            case .nth(let n): return n <= options.count ? pick(n - 1) : .retry
            }
        }
        var words = all.filter { !Self.fillers.contains($0) }
        if words.first == "number" { words.removeFirst() }
        if let n = NumberWords.parse(words) { return (1...options.count).contains(n) ? pick(n - 1) : .retry }
        let said = ContactMatch.words(words.joined(separator: " "), possessive: true).filter { !Self.fillers.contains($0) }
        guard !said.isEmpty else { return .retry }
        let fits = options.indices.filter { i in
            let name = ContactMatch.words(options[i].label, possessive: false)
            return said.allSatisfy { w in name.contains { (ContactMatch.nameScore(w, $0) ?? 0) >= RecipientResolution.resolveAt } }
        }
        return fits.count == 1 ? pick(fits[0]) : .retry
    }

    /// The user chose this option, so its name counts as said.
    private func pick(_ i: Int) -> Reply {
        .outcome(RecipientResolution.handles(of: options[i], service: service, contactOnly: contactOnly))
    }
}

/// Recipient resolution (plan C2): the recipient words of a skill call and the candidates `contacts.find` gave, to one
/// contact and one handle, a question, or not found.
///
/// The safety rule: the result is never a contact whose name the user did not say. A candidate resolves alone only
/// when its score (`ContactMatch`) is at least `resolveAt` (70: an exact name, a one-letter slip, or the same sound
/// key of three sounds, "Shivon" for Siobhan) and no other candidate is within `ContactMatch.closeGap` of it. A weak
/// sound match (55: "Tim" for Tom, "Megan" for Morgan) alone asks "did you mean …?". Two plausible contacts ask which.
/// A contact with several handles the service can use asks which, unless exactly one is a mobile number (Messages).
/// A read (`contactOnly`) needs the contact, not a handle: it never asks about handles, and a contact with none still
/// resolves (its `address` is then empty).
///
/// Every caller in the app goes through `RecipientStep` (`NoHandsMac`), which looks the words up and asks the user, so a
/// name is settled the same way for a send and a read.
public enum RecipientResolution {
    public static let resolveAt = 70
    /// Options in one question; more than this is not one short line.
    public static let maxOptions = 4

    /// L3's entry point: the call's `recipient` words against the candidates for the call's service. A call that is
    /// not a Messages or Mail skill, or has no recipient, is not found.
    public static func resolve(_ call: SkillCall, candidates: [SkillCandidate]) -> RecipientOutcome {
        guard let service = RecipientService(skill: call.name) else { return .notFound(sayWhoLine(.messages)) }
        return resolve(words: call.text("recipient") ?? "", candidates: candidates, service: service)
    }

    public static func resolve(words: String, candidates: [SkillCandidate], service: RecipientService,
                               contactOnly: Bool = false) -> RecipientOutcome {
        let said = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return .notFound(sayWhoLine(service)) }
        // The user said the handle itself.
        if let address = service.address(SkillHandle(said.contains("@") ? .email : .phone, said)) {
            return .resolved(ResolvedRecipient(contact: nil, address: address))
        }
        let ranked = candidates.enumerated().sorted { ($0.1.score ?? 0, -$0.0) > ($1.1.score ?? 0, -$1.0) }.map(\.1)
        guard let top = ranked.first, let best = top.score, best > 0 else { return .notFound(notFoundLine(said, service)) }
        let plausible = ranked.filter { ($0.score ?? 0) >= best - ContactMatch.closeGap }
        let usable = contactOnly ? plausible : plausible.filter { !addresses($0, service).isEmpty }
        guard !usable.isEmpty else { return .notFound(noHandleLine(top.label, service)) }
        // Resolve alone only when no other contact is as plausible, even one that cannot be reached: "Emily" with two
        // Emilys asks, though only one has a phone number.
        if plausible.count == 1, best >= resolveAt { return handles(of: top, service: service, contactOnly: contactOnly) }
        let options = Array(usable.prefix(maxOptions))
        let line = options.count == 1 ? "did you mean \(name(options[0]))?" : "which one: \(list(options.map(name)))?"
        return .ask(RecipientQuestion(line: line, options: options, service: service, contactOnly: contactOnly))
    }

    /// A contact the user named or chose, to one handle, or a question about its handles.
    static func handles(of contact: SkillCandidate, service: RecipientService, contactOnly: Bool = false) -> RecipientOutcome {
        let usable = addresses(contact, service)
        if contactOnly { return .resolved(ResolvedRecipient(contact: contact, address: usable.first?.1 ?? "")) }
        guard !usable.isEmpty else { return .notFound(noHandleLine(contact.label, service)) }
        if usable.count == 1 { return .resolved(ResolvedRecipient(contact: contact, address: usable[0].1)) }
        if service == .messages {
            let mobile = usable.filter { pair in
                let label = (pair.0.label ?? "").lowercased()
                return pair.0.kind == .phone && ["mobile", "iphone", "cell"].contains { label.contains($0) }
            }
            if mobile.count == 1 { return .resolved(ResolvedRecipient(contact: contact, address: mobile[0].1)) }
        }
        let shown = usable.prefix(maxOptions).map { pair -> (SkillHandle, String) in
            let kind = pair.0.kind == .phone ? "phone" : "email"
            let label = pair.0.label.map { "\($0.lowercased()) \(kind)" } ?? kind
            return (pair.0, label)
        }
        let options = shown.map { pair in
            // Two handles with one label are told apart by the handle itself.
            let label = shown.filter { $0.1 == pair.1 }.count > 1 ? "\(pair.1) \(pair.0.value)" : pair.1
            return SkillCandidate(id: contact.id, label: label, handles: [pair.0], score: contact.score)
        }
        return .ask(RecipientQuestion(line: "which one for \(name(contact)): \(list(options.map(name)))?", options: options,
                                      service: service))
    }

    /// The contact's handles this service can use, each with its address, without repeats.
    static func addresses(_ c: SkillCandidate, _ service: RecipientService) -> [(SkillHandle, String)] {
        var seen: Set<String> = [], out: [(SkillHandle, String)] = []
        for h in c.handles { if let a = service.address(h), seen.insert(a).inserted { out.append((h, a)) } }
        return out
    }

    /// A label as a line shows it: one line, cut short (it comes from the address book).
    static func name(_ c: SkillCandidate) -> String { ClaudeRequestBuilder.screenText(c.label, limit: 40) }

    static func list(_ items: [String]) -> String {
        items.count < 2 ? items.joined() : items.dropLast().joined(separator: ", ") + " or " + items.last!
    }

    static func sayWhoLine(_ service: RecipientService) -> String {
        service == .mail ? "say who to email: a name or email address" : "say who to message: a name, phone number or email"
    }

    static func notFoundLine(_ said: String, _ service: RecipientService) -> String {
        let shown = ClaudeRequestBuilder.screenText(said, limit: 40)
        return service == .mail ? "no contact named \(shown): say their email address"
            : "no contact named \(shown): say their phone number or email"
    }

    static func noHandleLine(_ label: String, _ service: RecipientService) -> String {
        let shown = ClaudeRequestBuilder.screenText(label, limit: 40)
        return service == .mail ? "\(shown) has no email address in Contacts" : "\(shown) has no phone number or email in Contacts"
    }
}
