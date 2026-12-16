import Foundation

/// `scripts/name-eval.json` (plan P2): requests that name a person, some as the recognizer misreads them, with the
/// contacts they are resolved against. Scored end to end: the router's recipient, the user-words check (H1),
/// `ContactMatch` and `RecipientResolution`.
public struct NameFixture: Decodable, Sendable {
    public struct Contact: Decodable, Sendable {
        public var id: String
        public var given: String
        public var family: String?
        public var nickname: String?

        public var record: ContactRecord {
            ContactRecord(id: id, givenName: given, familyName: family ?? "", nickname: nickname ?? "",
                          handles: [SkillHandle(.phone, "+15550100100", label: "mobile"), SkillHandle(.email, "\(id)@example.com", label: "home")])
        }
    }

    public var contacts: [Contact]
    public var cases: [NameCase]
}

public struct NameCase: Decodable, Sendable {
    /// What the user says (the words spoken in `--speech` runs).
    public var say: String
    /// A misreading of `say` as a recognizer wrote it; text runs route this when present.
    public var heard: String?
    /// The contact id the message must go to, `ask` (the name fits several contacts) or `none` (it fits none).
    public var expect: String
    public var tags: [String]

    private enum Keys: String, CodingKey { case say, heard, expect, tags }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        say = try c.decode(String.self, forKey: .say)
        heard = try c.decodeIfPresent(String.self, forKey: .heard)
        expect = try c.decode(String.self, forKey: .expect)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
    }
}

/// Where one request's recipient ended up.
public enum NameOutcome: Equatable, Sendable {
    /// Resolved alone to this contact: the draft would go to them.
    case sent(String)
    /// A question to the user (which one, did you mean).
    case asked
    /// No contact, or the recipient was refused as unsaid.
    case notFound
    /// The router did not route a send with a recipient.
    case notRouted

    /// The router's call, resolved as the app does: `UserWords.names` against what was heard, then `ContactMatch` and
    /// `RecipientResolution` over the contacts.
    public static func of(_ call: SkillCall?, said: String, contacts: [ContactRecord]) -> NameOutcome {
        guard let call, let service = RecipientService(skill: call.name), let recipient = call.text("recipient"),
              !recipient.isEmpty else { return .notRouted }
        guard UserWords.names(recipient, in: said) else { return .notFound }
        switch RecipientResolution.resolve(words: recipient, candidates: ContactMatch.rank(recipient, in: contacts), service: service) {
        case .resolved(let r): return r.contact.map { .sent($0.id) } ?? .notFound
        case .ask(let q):
            // Which of one contact's handles is still that contact; "did you mean" or "which one" is a question.
            return q.options.count > 1 && Set(q.options.map(\.id)).count == 1 ? .sent(q.options[0].id) : .asked
        case .notFound: return .notFound
        }
    }
}

public enum NameScore: String, Sendable, CaseIterable {
    case right
    /// A message would go to someone the user did not mean.
    case wrongRecipient = "wrong recipient"
    /// The user is asked, or told no contact fits, when one contact was meant.
    case askedNeedlessly = "asked needlessly"
    /// Not routed as a send at all.
    case notRouted = "not routed"

    public static func of(_ outcome: NameOutcome, expect: String) -> NameScore {
        switch (outcome, expect) {
        case (.notRouted, _): return .notRouted
        case (.sent(let id), "ask"), (.sent(let id), "none"): _ = id; return .wrongRecipient
        case (.sent(let id), _): return id == expect ? .right : .wrongRecipient
        case (.asked, "ask"), (.asked, "none"), (.notFound, "none"), (.notFound, "ask"): return .right
        case (.asked, _), (.notFound, _): return .askedNeedlessly
        }
    }
}
