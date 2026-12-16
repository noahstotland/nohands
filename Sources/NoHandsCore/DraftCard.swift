import Foundation

/// A spoken reply to the draft card (plan C4). While the card is up it hears speech first.
public enum DraftReply: Equatable, Sendable {
    /// "send it": send the text on the card now.
    case send
    /// "cancel", "stop", "don't send": nothing is sent.
    case cancel
    /// "shorter", "softer", "more formal", "add that …", "change … to …": the model rewrites the draft.
    case edit(RewriteInstruction)
    /// Anything else. It never sends: it stops the countdown, and the card then waits for "send it".
    case other

    private static let fillers: Set<String> = ["ok", "okay", "um", "uh", "er", "so", "now", "please", "yeah", "actually", "and", "no", "hmm"]
    private static let sends: Set<String> = [
        "send", "send it", "send it now", "send now", "send that", "send the message", "send message", "send the text",
        "go ahead", "go ahead and send", "go ahead and send it", "yes send it", "yes send",
    ]
    private static let cancels: Set<String> = [
        "cancel", "cancel it", "don't send", "don't send it", "dont send", "dont send it", "do not send", "do not send it",
        "never mind", "forget it", "scrap it", "scrap that", "discard it", "discard",
    ]
    private static let styles: [String: RewriteStyle] = [
        "shorter": .shorter, "shorten it": .shorter, "shorten that": .shorter, "longer": .longer,
        "softer": .softer, "gentler": .softer, "warmer": .softer, "more gentle": .softer,
        "more formal": .formal, "formal": .formal, "less casual": .formal, "more casual": .casual, "casual": .casual,
        "less formal": .casual, "friendlier": .friendly, "more friendly": .friendly, "more polite": .polite,
        "politer": .polite, "clearer": .clearer, "simpler": .simpler, "more concise": .concise,
        "more professional": .professional,
    ]
    /// Words before a style that change nothing ("make it a bit shorter").
    private static let styleLeads: [[String]] = [["make", "it"], ["make", "that"], ["make", "this"], ["a", "bit"],
                                                 ["a", "little"], ["bit"], ["little"], ["slightly"], ["much"]]

    public static func parse(_ transcript: String) -> DraftReply {
        if StopWords.isStop(transcript) { return .cancel }
        let pairs = transcript.split(whereSeparator: \.isWhitespace)
            .map { (String($0), CommandGrammar.normalize(String($0)).joined()) }.filter { !$0.1.isEmpty }
        var words = pairs.map(\.0), tokens = pairs.map(\.1)
        while let first = tokens.first, fillers.contains(first) { words.removeFirst(); tokens.removeFirst() }
        while tokens.last == "please" { words.removeLast(); tokens.removeLast() }
        let phrase = tokens.joined(separator: " ")
        guard !phrase.isEmpty else { return .other }
        if sends.contains(phrase) { return .send }
        if cancels.contains(phrase) { return .cancel }
        var rest = tokens
        for lead in styleLeads where rest.starts(with: lead) { rest.removeFirst(lead.count) }
        if let style = styles[rest.joined(separator: " ")] { return .edit(.style(style)) }
        // The speaker's own words, as said, for the model.
        let said = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ".,!? "))
        switch tokens[0] {
        case "add", "also":
            // "add that I can talk tomorrow", "add I'll bring wine", "also say thanks"
            guard tokens.count >= 2, tokens != ["also", "say"] else { return .other }
            return .edit(.custom(said))
        case "change", "replace":
            // "change Friday to Saturday", "replace the time with six"
            let joiner = tokens[0] == "change" ? "to" : "with"
            guard let at = tokens.firstIndex(of: joiner), at > 1, at < tokens.count - 1 else { return .other }
            return .edit(.custom(said))
        default:
            return .other
        }
    }
}

/// The draft card's state (plan C4, decision D1): the text the user sees, and whether it is counting down to the send,
/// waiting for "send it", being rewritten, or finished. Pure: the card in `NoHandsMac` feeds it events and carries out
/// the effects. The text a send carries is always `text`, the one the card shows.
public struct DraftCardState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// The writer is still producing the text (L3 streams into the card): nothing can be sent, nothing counts down.
        case writing
        /// Shown, and sent when `left` reaches zero unless the user speaks.
        case countingDown(left: Duration)
        /// Shown, and sent only on "send it": no countdown (autonomy `ask`), or speech stopped it.
        case waiting
        /// The model is rewriting the text; the countdown does not run.
        case editing(RewriteInstruction)
        case sent(String)
        case cancelled
    }

    public enum Event: Equatable, Sendable {
        /// Time passed.
        case tick(Duration)
        /// Words the user said to the card (the attention word already removed).
        case heard(String)
        /// The text so far, while `writing`.
        case textArrived(String)
        /// The writer finished with this text.
        case written(String)
        /// The model's rewrite, cleaned.
        case rewritten(String)
        /// The rewrite failed; the line says why.
        case editFailed(String)
        /// A spoken stop, from the pipeline's stop path.
        case stop
    }

    public enum Effect: Equatable, Sendable {
        case none
        /// Ask the model to rewrite `text` by `instruction`, then send `.rewritten` or `.editFailed`.
        case rewrite(text: String, RewriteInstruction)
        case send(String)
        case cancel
    }

    /// How long a card waiting for "send it" stays up with no speech before it cancels itself.
    public static let idleLimit: Duration = .seconds(60)
    public static let waitNote = "say send it, a change, or stop"

    public let recipient: String?
    public let sendAfter: Duration?
    public private(set) var text: String
    public private(set) var phase: Phase
    /// A short line under the text: why the countdown stopped, why an edit failed.
    public private(set) var note: String?
    private var idle: Duration = .zero

    /// `writing` opens the card before its text is complete (L3); otherwise it starts counting down (or waiting).
    public init(recipient: String?, text: String, sendAfter: Duration?, writing: Bool = false) {
        self.recipient = recipient; self.text = text; self.sendAfter = sendAfter
        phase = .writing
        if !writing { start() }
    }

    public var isFinished: Bool {
        switch phase { case .sent, .cancelled: true; default: false }
    }

    private mutating func start() {
        idle = .zero
        if let sendAfter { phase = .countingDown(left: sendAfter) } else { phase = .waiting }
    }

    private mutating func finish(_ effect: Effect) -> Effect {
        switch effect {
        case .send(let t): phase = .sent(t)
        default: phase = .cancelled
        }
        return effect
    }

    @discardableResult
    public mutating func handle(_ event: Event) -> Effect {
        guard !isFinished else { return .none }
        switch event {
        case .stop:
            return finish(.cancel)
        case .tick(let d):
            switch phase {
            case .countingDown(let left):
                if left - d <= .zero { return finish(.send(text)) }
                phase = .countingDown(left: left - d)
            case .waiting:
                idle += d
                if idle >= Self.idleLimit { return finish(.cancel) }
            default: break
            }
            return .none
        case .textArrived(let t):
            if phase == .writing { text = t }
            return .none
        case .written(let t):
            guard phase == .writing else { return .none }
            text = t
            guard t.contains(where: { !$0.isWhitespace }) else { return finish(.cancel) }
            start()
            return .none
        case .rewritten(let t):
            guard case .editing = phase else { return .none }
            if t.contains(where: { !$0.isWhitespace }) { text = t }
            note = nil
            start()
            return .none
        case .editFailed(let why):
            guard case .editing = phase else { return .none }
            note = why
            phase = .waiting
            idle = .zero
            return .none
        case .heard(let words):
            let reply = DraftReply.parse(words)
            if reply == .cancel { return finish(.cancel) }
            let shown: Bool
            switch phase {
            case .countingDown, .waiting: shown = true
            default: shown = false
            }
            idle = .zero
            switch reply {
            case .cancel: return .none
            case .send:
                return shown ? finish(.send(text)) : .none
            case .edit(let how):
                guard shown else { return .none }
                note = nil
                phase = .editing(how)
                return .rewrite(text: text, how)
            case .other:
                if shown { phase = .waiting; note = Self.waitNote }
                return .none
            }
        }
    }
}

/// What the draft card panel draws. Built from the state; the panel shows `text` in full, never cut.
public struct DraftCardContent: Equatable, Sendable {
    public var title: String
    public var text: String
    public var status: String
    /// The share of the countdown left, 0 to 1; nil with no countdown running.
    public var progress: Double?
    /// The model is working (writing or rewriting).
    public var busy: Bool
    public var hint: String

    public init(title: String, text: String, status: String, progress: Double? = nil, busy: Bool = false, hint: String) {
        self.title = title; self.text = text; self.status = status; self.progress = progress; self.busy = busy; self.hint = hint
    }

    public static let draftHint = "say: shorter · softer · more formal · add that … · send it · stop"
    public static let confirmHint = "say: yes · no · stop"

    public init(_ s: DraftCardState) {
        title = s.recipient.map { "To \($0)" } ?? "Message"
        text = s.text
        hint = Self.draftHint
        progress = nil
        busy = false
        switch s.phase {
        case .writing: status = "writing…"; busy = true
        case .countingDown(let left):
            let seconds = Int((Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18).rounded(.up))
            status = "sending in \(max(1, seconds)) s"
            if let total = s.sendAfter, total > .zero { progress = max(0, min(1, left / total)) }
        case .waiting: status = s.note ?? "say send it to send"
        case .editing: status = "rewriting…"; busy = true
        case .sent: status = "sending"
        case .cancelled: status = "not sent"
        }
    }

    /// The same surface asking a spoken yes ("say yes to send a text message").
    public static func confirm(_ what: String) -> DraftCardContent {
        DraftCardContent(title: "Confirm", text: what, status: "say yes to go ahead", hint: confirmHint)
    }
}
