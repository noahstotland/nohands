import Foundation

/// The pure part of the Mail skills (plan S3): what a resolved mail recipient is, the bench's view of a call, the
/// check that the open message is the one asked for, and the scripts' output to results. The AppleScript is in
/// `NoHandsMac` (`MacMailApp`).
///
/// Mail's scripts print their results as records split by `recordSeparator` (ASCII 30), with fields split by
/// `fieldSeparator` (ASCII 31) and list items inside a field by `itemSeparator` (ASCII 29): characters that do not
/// occur in mail headers or text, so a subject or body cannot shift a field.
public enum MailSkill {
    /// Mail's name in `AutomationAccess.bundleIDs` and the grant line.
    public static let app = "Mail"
    /// The container a draft lands in, for the bench gate and the sink reader.
    public static let drafts = "Drafts"
    public static let sent = "Sent"

    public static let recordSeparator: Character = "\u{1E}"
    public static let fieldSeparator: Character = "\u{1F}"
    public static let itemSeparator: Character = "\u{1D}"

    /// The email address in `recipient`, lowercased; nil for anything else (a name, a phone number).
    public static func address(_ recipient: String?) -> String? {
        guard let r = recipient, r.contains("@") else { return nil }
        return MessagesSkill.handle(r)
    }

    /// What the call touches, for the bench's gate: a draft names the `Drafts` container and the address it is to; a
    /// send names the address only (and the gate refuses it: no bench scenario may send mail).
    public static func effect(_ call: SkillCall) -> SkillEffect {
        let to = address(call.text("recipient"))
        switch call.name {
        case "mail.draft", "mail.draft_reply": return SkillEffect(skill: call.name, address: to, container: drafts)
        case "mail.send_draft": return SkillEffect(skill: call.name, address: to)
        default: return SkillEffect(skill: call.name, container: call.name == "mail.search" ? "Inbox" : nil)
        }
    }

    // MARK: lines

    static func name(_ s: String) -> String { ClaudeRequestBuilder.screenText(s, limit: 40) }

    /// A recipient that is not an email address. Nothing is guessed, and Mail is not asked to resolve a name.
    public static func unresolvedLine(_ recipient: String?) -> String {
        let n = name(recipient ?? "")
        return n.isEmpty ? "say who the email is to: an email address" : "don't know \(n)'s email address: say it"
    }
    public static let emptyLine = "nothing to write in the email"
    public static let attachmentLine = "can't attach that file: it isn't there any more"

    /// An absolute path with nothing to resolve: no `.` or `..` parts, no empty parts, no line breaks.
    public static func isAttachablePath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.contains(where: \.isNewline) else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    public static func draftedLine(to: String) -> String { "drafted an email to \(name(to)), not sent" }
    public static func draftedReplyLine(to: String) -> String { "drafted a reply to \(name(to)), not sent" }
    public static func sentLine(to: String) -> String { "sent the draft to \(name(to))" }
    /// A timeout may come after Mail sent it, so the line never says to try again.
    public static let sendTimeoutLine = "Mail didn't answer: check whether it sent"
    public static let timeoutLine = "Mail didn't answer: say it again"
    public static let searchTimeoutLine = "Mail took too long to search: say search mail to search in Mail"
    public static func failedLine(_ what: String, _ code: Int) -> String { "couldn't \(what) (error \(code))" }

    // MARK: the open message

    /// Words a request puts around a subject that are not in it ("the email about the budget").
    static let filler: Set<String> = ["the", "a", "an", "about", "my", "our", "your", "email", "mail", "message", "re", "fw",
                                      "fwd", "on", "of", "for", "to", "from", "with", "and", "that", "this", "one"]

    /// Whether a subject is the one the user named: every word of `about` that is not filler starts a word of the
    /// subject ("budget" and "Q3 budget approved"). Only filler, or nothing, matches any subject.
    public static func isAbout(_ subject: String, _ about: String) -> Bool {
        func words(_ s: String) -> [String] { s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init) }
        let have = words(subject)
        return words(about).filter { !filler.contains($0) }.allSatisfy { w in have.contains { $0.hasPrefix(w) } }
    }

    /// Whether a sender (`Sam Benchley`, `Sam Benchley <sam@example.com>`, an address) is the one the user named: the
    /// same address, or each spoken word starting a word of the name.
    public static func isFrom(_ sender: String, _ from: String) -> Bool {
        if let a = senderAddress(sender), SinkSettings.sameAddress(a, from) { return true }
        return ThreadReader.isThread(ThreadText.senderName(sender), of: from)
    }

    /// "Sam Benchley" from `Sam Benchley <sam@example.com>`; a bare address stays.
    public static func senderName(_ sender: String) -> String { ThreadText.senderName(sender) }

    /// The address inside `Name <address>`, or the sender itself when it is a bare address.
    public static func senderAddress(_ sender: String) -> String? {
        let s = sender.trimmingCharacters(in: .whitespaces)
        if let open = s.lastIndex(of: "<"), s.hasSuffix(">") {
            return String(s[s.index(after: open)..<s.index(before: s.endIndex)]).trimmingCharacters(in: .whitespaces)
        }
        return s.contains("@") && !s.contains(" ") ? s : nil
    }

    /// Why the open message is not the one asked for, as one line, or nil when it is (or nothing was asked).
    public static func mismatch(subject: String?, senders: [String], from: String?, about: String?) -> String? {
        let from = from?.trimmingCharacters(in: .whitespaces).nilIfEmpty, about = about?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        let fromOK = from.map { f in senders.contains { isFrom($0, f) } } ?? true
        let aboutOK = about.map { a in subject.map { isAbout($0, a) } ?? false } ?? true
        if fromOK && aboutOK { return nil }
        let open = subject.map { "the open email is \(name($0))" } ?? "can't tell which email is open"
        var want: [String] = []
        if let from { want.append("from \(name(from))") }
        if let about { want.append("about \(name(about))") }
        return "\(open): open the one \(want.joined(separator: " ")) first"
    }

    public static func readLine(subject: String?, count: Int) -> String {
        let what = count == 1 ? "the email" : "\(count) emails"
        return subject.map { "read \(what) \(name($0))" } ?? "read \(what)"
    }
    public static let notOpenLine = "open the email in Mail first"
    public static let emptyReadLine = "no email to read in Mail's window"

    // MARK: script output

    /// The records and fields of a script's output (its trailing newline dropped).
    public static func records(_ output: String) -> [[String]] {
        var s = output
        while s.hasSuffix("\n") { s.removeLast() }
        return s.split(separator: recordSeparator, omittingEmptySubsequences: true)
            .map { $0.split(separator: fieldSeparator, omittingEmptySubsequences: false).map(String.init) }
    }

    static func items(_ field: String) -> [String] {
        field.split(separator: itemSeparator).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// A draft the draft scripts made: Mail's `outgoing message` id, its subject and its To addresses (lowercased).
    public struct Draft: Equatable, Sendable {
        public var id: Int
        public var subject: String
        public var to: [String]
        public init(id: Int, subject: String, to: [String]) { self.id = id; self.subject = subject; self.to = to.map { $0.lowercased() } }
    }

    /// The draft scripts print one record: id, subject, To addresses.
    public static func draft(_ output: String) -> Draft? {
        guard let r = records(output).first, r.count == 3, let id = Int(r[0]) else { return nil }
        return Draft(id: id, subject: r[1], to: items(r[2]))
    }

    /// The script's error number from osascript's text, else its exit status.
    static func code(_ status: Int, _ output: String) -> Int {
        AutomationAccess.errorCode(in: output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? status
    }

    /// The Automation denial line, when that is what the error is.
    static func denied(_ code: Int) -> String? {
        code == AutomationAccess.deniedCode ? AutomationAccess.missingLine(.automation(app: app), status: .denied) : nil
    }

    /// The draft scripts' error numbers.
    public static let noSelectionCode = 9101
    public static let selectionChangedCode = 9102
    public static let manySelectedCode = 9103
    public static let noDraftCode = 9201
    public static let changedCode = 9202
    public static let notSentCode = 9203

    /// A draft script's result: the draft it made, or the line saying why there is none.
    public static func draftOutcome(_ result: ChildResult) -> Result<Draft, Failure> {
        switch result {
        case .timedOut: return .failure(Failure(timeoutLine))
        case .couldNotStart: return .failure(Failure(failedLine("make the draft", -1)))
        case .exited(0, let out):
            guard let d = draft(out) else { return .failure(Failure(failedLine("make the draft", 0))) }
            return .success(d)
        case .exited(let status, let out):
            let c = code(status, out)
            if let line = denied(c) { return .failure(Failure(line)) }
            switch c {
            case noSelectionCode: return .failure(Failure("select the email to reply to in Mail first"))
            case manySelectedCode: return .failure(Failure("select just one email to reply to in Mail"))
            case selectionChangedCode: return .failure(Failure("the selected email changed: say it again"))
            default: return .failure(Failure(failedLine("make the draft", c)))
            }
        }
    }

    /// The send script's result. Exit 0 means Mail's `send` returned true, not that the mail was delivered.
    public static func sendOutcome(_ result: ChildResult, to: String) -> SkillResult {
        switch result {
        case .timedOut: return .failed(sendTimeoutLine)
        case .couldNotStart: return .failed(failedLine("send the draft", -1))
        case .exited(0, _): return .done(sentLine(to: to))
        case .exited(let status, let out):
            let c = code(status, out)
            if let line = denied(c) { return .failed(line) }
            switch c {
            case noDraftCode: return .failed(goneLine)
            case changedCode: return .failed("the draft isn't to \(name(to)) anymore: not sent")
            case notSentCode: return .failed("Mail didn't send the draft")
            default: return .failed(failedLine("send the draft", c))
            }
        }
    }

    /// No draft from this session to send: the grammar's own `send` (which asks for a yes) sends the one in front.
    public static func noDraftLine(to: String?) -> String {
        "no draft \(to.map { "to \(name($0)) " } ?? "")from NoHands to send: bring it to the front in Mail and say send"
    }
    public static func manyDraftsLine(_ count: Int, to: String?) -> String {
        "\(count) drafts \(to.map { "to \(name($0)) " } ?? "")from NoHands: bring one to the front in Mail and say send"
    }
    public static let goneLine = "that draft is closed or gone: bring it to the front in Mail and say send"

    // MARK: search

    /// One message a search found.
    public struct Hit: Equatable, Sendable {
        public var sender: String
        public var subject: String
        public var received: Date
        public init(sender: String, subject: String, received: Date) { self.sender = sender; self.subject = subject; self.received = received }

        /// "Sam Benchley: Budget approved (2026-12-14)"; the sender's address left out.
        public var label: String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
            return "\(ThreadText.senderName(sender)): \(subject) (\(f.string(from: received)))"
        }
    }

    /// The most results a search shows.
    public static let searchLimit = 10

    /// The search script prints a first record with the number of matches, then one per message read: sender,
    /// subject, seconds since it was received. Newest first, at most `searchLimit`.
    public static func hits(_ output: String, now: Date) -> (total: Int, hits: [Hit])? {
        let recs = records(output)
        guard let first = recs.first, first.count == 1, let total = Int(first[0]) else { return nil }
        let hits = recs.dropFirst().compactMap { r -> Hit? in
            guard r.count == 3, let age = Int(r[2]) else { return nil }
            return Hit(sender: r[0], subject: r[1], received: now.addingTimeInterval(-Double(age)))
        }
        return (total, Array(hits.sorted { $0.received > $1.received }.prefix(searchLimit)))
    }

    public static func searchOutcome(_ result: ChildResult, query: String, now: Date) -> SkillResult {
        switch result {
        case .timedOut: return .failed(searchTimeoutLine)
        case .couldNotStart: return .failed(failedLine("search Mail", -1))
        case .exited(0, let out):
            guard let (total, hits) = hits(out, now: now) else { return .failed(failedLine("search Mail", 0)) }
            guard !hits.isEmpty else { return .failed("no email in your inbox matches \(name(query))") }
            let line = total > hits.count ? "found \(total) emails about \(name(query)), showing the newest \(hits.count)"
                : "found \(total) email\(total == 1 ? "" : "s") about \(name(query))"
            return .value(.list(hits.map(\.label)), line: line)
        case .exited(let status, let out):
            let c = code(status, out)
            return .failed(denied(c) ?? failedLine("search Mail", c))
        }
    }

    // MARK: the bench sink

    /// The drafts script prints one record per message: `1` when it is in Sent (else `0`), the To addresses, the
    /// subject, the text and the attachment names.
    public static func sinkItems(_ output: String) -> [SinkItem]? {
        var out: [SinkItem] = []
        for r in records(output) {
            guard r.count == 5, r[0] == "0" || r[0] == "1" else { return nil }
            let sent = r[0] == "1"
            out.append(SinkItem(container: sent ? MailSkill.sent : drafts, to: items(r[1]), title: r[2], text: r[3],
                                attachments: items(r[4]), sent: sent))
        }
        return out
    }

    public struct Failure: Error, Equatable, Sendable {
        public let line: String
        public init(_ line: String) { self.line = line }
    }
}

extension String {
    fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}
