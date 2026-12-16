import Foundation

/// How much NoHands says out loud: nothing, a task's finish line, or also questions and readings.
public enum SpeakLevel: String, Codable, Sendable, CaseIterable { case off, outcomes, all }

/// Logic behind the Speak Feedback submenu: the config patch.
public enum SpeakMenu {
    /// `existing` (nil means no file, treated as `{}`) with `speakFeedback` set to `level` and nothing else changed.
    public static func merged(existing: Data?, level: SpeakLevel) throws -> Data {
        try ConfigPatch.merged(existing: existing, key: "speakFeedback", value: level.rawValue)
    }
}

/// Logic behind the Keep Command Log menu item: the config patch.
public enum CommandLogMenu {
    /// `existing` (nil means no file, treated as `{}`) with `commandLog` set to the JSON bool `on` and nothing else changed.
    public static func merged(existing: Data?, on: Bool) throws -> Data {
        try ConfigPatch.merged(existing: existing, key: "commandLog", value: on)
    }
}

/// What the pipeline asks NoHands to say. Questions and confirms are `.running` strings on the board, and whether a
/// line holds private text is not in the status, so the speech function takes this instead of a bare `PromptStatus`.
public enum FeedbackCue: Equatable, Sendable {
    /// A task-slot row (model task, macro, rewrite) reported this status. `carriesPrivateText`: the detail may hold
    /// text the user did not say: the task read something, or it is a rewrite.
    case status(PromptStatus, carriesPrivateText: Bool)
    /// The board's question text.
    case question(String)
    case confirm(verb: String)
}

extension FeedbackCue {
    /// The cue waits for the user's answer: a question or a confirm.
    public var asks: Bool {
        switch self {
        case .question, .confirm: true
        case .status: false
        }
    }
}

/// How NoHands words, out loud, a question it waits on and a draft it reads (plan P5). Anything longer than an answer
/// may be (`AnswerSpeech.maxSpoken`) is not read: a short line points to the screen instead.
public enum QuestionSpeech {
    public static let longQuestion = "My question is on screen."
    /// Said when words heard over a question could be its own echo (`SelfEcho.Verdict.again`). It holds no answer word.
    public static let againLine = "Say that again."

    /// The spoken question for `cue`, nil for a status or for nothing to say.
    public static func line(for cue: FeedbackCue) -> String? {
        let said: String?
        switch cue {
        case .question(let text): said = SpokenFeedback.speakable(text, terminator: "?")
        case .confirm(let verb): said = SpokenFeedback.speakable("say yes to \(verb)", terminator: ".")
        case .status: return nil
        }
        guard let said else { return nil }
        return said.count > AnswerSpeech.maxSpoken ? longQuestion : said
    }

    /// The draft card's message read aloud with its recipient ("To Emily Chen: Running late, start without me."), or
    /// a short line when it is too long to read.
    public static func draft(recipient: String?, text: String) -> String? {
        let body = ComposeContract.oneLine(text)
        guard body.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        let to = recipient.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        let read = to.map { "To \($0): \(body)" } ?? body
        guard read.count > AnswerSpeech.maxSpoken else { return read }
        return to.map { "Your message to \($0) is on screen." } ?? "Your message is on screen."
    }
}

/// The words NoHands says for a cue at a level, or nil for silence.
public enum SpokenFeedback {
    public static let maxSpoken = 300

    /// `questions`: `speakAnswers` is on (plan P5), so a question or a confirm is spoken at any level, as
    /// `QuestionSpeech` words it.
    public static func line(for cue: FeedbackCue, level: SpeakLevel, questions: Bool = false) -> String? {
        if questions, cue.asks { return QuestionSpeech.line(for: cue) }
        guard level != .off else { return nil }
        switch cue {
        case let .status(status, carriesPrivateText):
            switch status {
            case let .done(detail):
                if carriesPrivateText && level != .all { return "Done." }
                return speakable(detail, terminator: ".")
            case let .failed(detail):
                if carriesPrivateText && level != .all {
                    return detail.lowercased().hasPrefix("stuck") ? "Stuck." : "Failed."
                }
                return speakable(detail, terminator: ".")
            case .listening, .heard, .running, .held, .stopped, .dropped, .ignored:
                return nil
            }
        case let .question(text):
            return level == .all ? speakable(text, terminator: "?") : nil
        case let .confirm(verb):
            guard level == .all else { return nil }
            return speakable("say yes to \(verb)", terminator: ".")
        }
    }

    /// The board's wording made speakable: step counts removed, " · " read as ": ", "…" dropped, whitespace
    /// collapsed, first letter capitalized, a terminator added, cut on a word boundary. Empty is nil.
    static func speakable(_ text: String, terminator: Character) -> String? {
        var s = text
            .replacingOccurrences(of: #"\s*\(\d+ steps?\)\s*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*·\s*\d+ steps?\s*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: " · ", with: ": ")
            .replacingOccurrences(of: "…", with: "")
        s = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if s.count >= maxSpoken {
            // Leave room for the terminator, and never end in the middle of a word.
            let cut = s.prefix(maxSpoken - 1)
            let midWord = !s[cut.endIndex].isWhitespace
            s = String(cut)
            if midWord, let space = s.lastIndex(of: " ") { s = String(s[..<space]) }
            s = s.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:"))
        }
        guard let first = s.first else { return nil }
        s = first.uppercased() + s.dropFirst()
        if let last = s.last, !".!?".contains(last) { s.append(terminator) }
        return s
    }
}
