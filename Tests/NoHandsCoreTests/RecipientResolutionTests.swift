import Testing
import NoHandsCore

private let mobile = SkillHandle(.phone, "+1 (555) 010-0100", label: "mobile")
private let home = SkillHandle(.phone, "555 010 0101", label: "home")
private let workMail = SkillHandle(.email, "Emily@Work.example", label: "work")
private let homeMail = SkillHandle(.email, "emily@home.example", label: "home")

private func c(_ id: String, _ label: String, _ score: Int?, _ handles: [SkillHandle] = [mobile]) -> SkillCandidate {
    SkillCandidate(id: id, label: label, handles: handles, score: score)
}

/// Words and candidates to one contact and one handle, a question, or not found; never a contact the user did not name.
@Test func recipientWordsResolveOnlyToANamedContact() {
    let chen = c("e1", "Emily Chen", 100), benchley = c("e2", "Emily Benchley", 100)
    // (words, candidates, service, want: "resolved <id> <address>", "ask <option ids>", or "none")
    let table: [(String, [SkillCandidate], RecipientService, String)] = [
        ("emily chen", [chen], .messages, "resolved e1 +15550100100"),                     // unique
        ("emily", [benchley, chen], .messages, "ask e2 e1"),                                // ambiguous
        ("emily", [chen, c("e2", "Emily Benchley", 100, [])], .messages, "ask e1"),         // the other Emily has no phone
        ("emily", [chen, c("e3", "Emilie Stone", 88)], .messages, "resolved e1 +15550100100"),
        ("shivon", [c("s1", "Siobhan Kelly", 74)], .messages, "resolved s1 +15550100100"),  // a strong sound match
        ("x", [c("s1", "Siobhan Kelly", RecipientResolution.resolveAt)], .messages, "resolved s1 +15550100100"),
        ("x", [c("s1", "Siobhan Kelly", RecipientResolution.resolveAt - 1)], .messages, "ask s1"),   // below the line
        ("megan", [c("m1", "Morgan Reyes", ContactMatch.weakSound)], .messages, "ask m1"),            // weak alone asks
        ("megan", [c("m1", "Morgan Reyes", nil)], .messages, "none"),                                  // no score: no match
        ("zachary", [], .messages, "none"),                                                            // missing
        ("", [chen], .messages, "none"),
        ("emily chen", [c("e1", "Emily Chen", 100, [workMail])], .messages, "resolved e1 emily@work.example"),
        ("emily chen", [c("e1", "Emily Chen", 100, [mobile])], .mail, "none"),              // no email for Mail
        ("emily chen", [c("e1", "Emily Chen", 100, [home, mobile, workMail])], .messages, "resolved e1 +15550100100"),
        ("emily chen", [c("e1", "Emily Chen", 100, [home, workMail])], .messages, "ask e1 e1"),          // which handle
        ("emily chen", [c("e1", "Emily Chen", 100, [workMail, homeMail])], .mail, "ask e1 e1"),
        ("emily chen", [c("e1", "Emily Chen", 100, [mobile, mobile])], .messages, "resolved e1 +15550100100"),
        ("+1 555 010 0199", [], .messages, "resolved - +15550100199"),                      // the handle itself
    ]
    for (words, candidates, service, want) in table {
        let got: String
        switch RecipientResolution.resolve(words: words, candidates: candidates, service: service) {
        case .resolved(let r): got = "resolved \(r.contact?.id ?? "-") \(r.address)"
        case .ask(let q): got = (["ask"] + q.options.map(\.id)).joined(separator: " ")
        case .notFound: got = "none"
        }
        #expect(got == want, "\(words) \(candidates.map(\.label)) \(service)")
    }
    // The resolved call is one `messages.send` accepts: the recipient is a handle, not a name.
    let send = try! SkillCall.decode(["skill": "messages.send", "fields": ["recipient": "emily chen", "body": "late", "wording": "reported"]])
    guard case .resolved(let r) = RecipientResolution.resolve(send, candidates: [chen]) else { Issue.record("send"); return }
    #expect(MessagesSkill.effect(r.apply(to: send)).address == "+15550100100")
}

/// A spoken answer picks an option back, or cancels, or asks again.
@Test func aSpokenAnswerPicksTheRecipient() {
    let people = RecipientResolution.resolve(words: "emily", candidates: [c("e1", "Emily Chen", 100), c("e2", "Emily Benchley", 100)],
                                             service: .messages)
    let handles = RecipientResolution.resolve(words: "emily chen", candidates: [c("e1", "Emily Chen", 100, [workMail, homeMail])],
                                              service: .mail)
    let weak = RecipientResolution.resolve(words: "megan", candidates: [c("m1", "Morgan Reyes", 55)], service: .messages)
    // (question, answer, want: "resolved <id> <address>", "cancel", "retry")
    let table: [(RecipientOutcome, String, String)] = [
        (people, "the first one", "resolved e1 +15550100100"),
        (people, "second", "resolved e2 +15550100100"),
        (people, "Emily Chen", "resolved e1 +15550100100"),
        (people, "Benchley", "resolved e2 +15550100100"),
        (people, "Emily", "retry"),                         // still both
        (people, "the third one", "retry"),
        (people, "yes", "retry"),                           // yes picks only a lone option
        (people, "stop", "cancel"),
        (people, "neither", "cancel"),
        (handles, "her work email", "resolved e1 emily@work.example"),
        (handles, "home", "resolved e1 emily@home.example"),
        (handles, "number 2", "resolved e1 emily@home.example"),
        (weak, "yes", "resolved m1 +15550100100"),
        (weak, "no", "cancel"),
        (weak, "Tom", "retry"),
    ]
    for (outcome, answer, want) in table {
        guard case .ask(let q) = outcome else { Issue.record("not a question: \(outcome)"); continue }
        let got: String
        switch q.reply(answer) {
        case .outcome(.resolved(let r)): got = "resolved \(r.contact?.id ?? "-") \(r.address)"
        case .outcome(let other): got = "\(other)"
        case .cancel: got = "cancel"
        case .retry: got = "retry"
        }
        #expect(got == want, "\(q.line) <- \(answer)")
    }
}

/// A recognizer's misspelling of a contact's name sends to them; another name that only resembles one asks (name-eval).
@Test func onlyTheSameSpokenNameResolvesAlone() {
    let book = [("siobhan", "Siobhán", "O'Neill"), ("caitlin", "Caitlin", "Moore"), ("niamh", "Niamh", "Byrne"),
                ("kieran", "Kieran", "Walsh"), ("mark", "Mark", "Hughes"), ("ciara", "Ciara", "Doyle"), ("cara", "Cara", "Bell")]
        .map { ContactRecord(id: $0.0, givenName: $0.1, familyName: $0.2, handles: [mobile]) }
    let margaux = ContactRecord(id: "margaux", givenName: "Margaux", familyName: "Leroy", handles: [mobile])
    // (said, the address book, want: "resolved <id>" or "ask <option ids>")
    let table: [(String, [ContactRecord], String)] = [
        ("Shivon", book, "resolved siobhan"), ("Shavon", book, "resolved siobhan"), ("Katelyn", book, "resolved caitlin"),
        ("Kaitlyn", book, "resolved caitlin"), ("Kiran", book, "resolved kieran"), ("Byrne", book, "resolved niamh"),
        ("Margo", book + [margaux], "resolved margaux"),       // the same name, its French ending silent
        ("Kiera", book, "ask cara ciara kieran"),              // Ciara as the recognizer writes it; never Kieran alone
        ("Margo", book, "ask mark"),
        ("Piran", book, "ask kieran niamh"),
        ("Neeve", book, "ask niamh"),                          // a short key stays weak
    ]
    for (said, records, want) in table {
        let got: String
        switch RecipientResolution.resolve(words: said, candidates: ContactMatch.rank(said, in: records), service: .messages) {
        case .resolved(let r): got = "resolved \(r.contact?.id ?? "-")"
        case .ask(let q): got = (["ask"] + q.options.map(\.id)).joined(separator: " ")
        case .notFound: got = "none"
        }
        #expect(got == want, "\(said)")
    }
}
