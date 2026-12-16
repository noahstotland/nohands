import Foundation

/// The writer (plan L3): what code decides around the one model call that composes a message from the user's request
/// and the thread, under the compose contract (`ComposeContract.rule`, the only place the rule is written).
public enum Writer {
    /// The thread the writer sees: the newest `maxTurns` messages within C1's token budget (`ThreadLimits`, 1500
    /// estimated tokens, 1200 characters a message). The local model's window is 8192 tokens
    /// (`OllamaRequestBuilder.numCtx`): the system prompt with the rule is about 450, the request and recipient under
    /// 100, the answer at most `ComposeContract`'s 1024, so the thread's 1500 leave room to spare. Twelve messages are
    /// enough to show the user's register and what the reply answers; older ones only slow the call.
    public static let maxTurns = 12
    public static let threadLimits = ThreadLimits(count: maxTurns)

    /// The writer's call: the thread cut as above and sanitized as a thread read is, `me` for the user. `writing` is the
    /// user's standing instruction (`AppConfig.writingInstructions`).
    public static func prompt(request: String, recipient: String, turns: [SkillTurn], writing: String? = nil) -> ModelPrompt {
        let cut = ThreadReader.prepared(turns, threadLimits).turns
        return ComposeContract.prompt(request: request, recipient: recipient.isEmpty ? "(none)" : recipient,
                                      thread: cut.map { ThreadTurn(speaker: $0.speaker, text: $0.text) }, maxTurns: maxTurns,
                                      writing: writing)
    }

    /// Whether a call names a person who must be resolved to one contact and one handle before it runs: a Messages or
    /// Mail skill with a `recipient`. `messages.read_thread` and `mail.draft_reply` keep the spoken name: they match it
    /// against the open thread's title or the selected mail's sender, and a reply goes to the address Mail already has.
    public static func needsRecipient(_ call: SkillCall) -> Bool {
        RecipientService(skill: call.name) != nil && call.text("recipient") != nil
            && !["messages.read_thread", "mail.draft_reply"].contains(call.name)
    }

    /// A send whose recipient is not in the user's words (H1): it is refused before any lookup, read or writing.
    public static let unsaidRecipientLine = "say who to send it to"

    /// The row while `contacts.find` runs.
    public static func findingLine(_ words: String) -> String { "finding \(ClaudeRequestBuilder.screenText(words, limit: 40))…" }

    /// `mail.read_message` for a reply's context: the open mail, checked against the sender and subject said.
    public static func readMessage(from: String?, about: String?) -> SkillCall {
        var fields: [String: SkillValue] = [:]
        if let from, !from.isEmpty { fields["from"] = .text(from) }
        if let about, !about.isEmpty { fields["about"] = .text(about) }
        return SkillCall(name: "mail.read_message", fields: fields)
    }

    // The calls of the chain, built here because only `NoHandsCore` makes a `SkillCall` without decoding one.

    public static func findContact(_ words: String) -> SkillCall { SkillCall(name: "contacts.find", fields: ["name": .text(words)]) }
    public static func openThread(_ address: String) -> SkillCall {
        SkillCall(name: "messages.open_thread", fields: ["recipient": .text(address)])
    }
    /// `name` is the contact's name: `messages.read_thread` refuses a thread whose title it does not match.
    public static func readThread(_ name: String) -> SkillCall {
        SkillCall(name: "messages.read_thread", fields: ["recipient": .text(name)])
    }
}

/// A JSON answer read while it streams in.
public enum PartialJSON {
    /// What has arrived of the string value of `key` in a JSON object cut off anywhere, escapes decoded (a cut escape
    /// is left out until it is whole); nil before the value starts. The writer's answer is `{"text": "…"}`.
    public static func string(_ key: String, in partial: String) -> String? {
        let s = Array(partial.unicodeScalars)
        let name = Array("\"\(key)\"".unicodeScalars)
        guard s.count >= name.count, let at = (0...(s.count - name.count)).first(where: { Array(s[$0..<$0 + name.count]) == name })
        else { return nil }
        var i = at + name.count
        func skipSpace() { while i < s.count, s[i].properties.isWhitespace { i += 1 } }
        skipSpace()
        guard i < s.count, s[i] == ":" else { return nil }
        i += 1
        skipSpace()
        guard i < s.count, s[i] == "\"" else { return nil }
        i += 1
        var out = String.UnicodeScalarView()
        var high: UInt32?
        func hex(_ from: Int) -> UInt32? {
            guard from + 4 <= s.count else { return nil }
            return UInt32(String(String.UnicodeScalarView(s[from..<from + 4])), radix: 16)
        }
        while i < s.count {
            let c = s[i]
            if c == "\"" { break }
            guard c == "\\" else { out.append(c); i += 1; continue }
            guard i + 1 < s.count else { break }
            let e = s[i + 1]
            switch e {
            case "n": out.append("\n")
            case "t": out.append("\t")
            case "r": out.append("\r")
            case "b", "f": break
            case "u":
                guard let v = hex(i + 2) else { return String(out) }
                i += 4
                if (0xD800..<0xDC00).contains(v) { high = v }
                else if (0xDC00..<0xE000).contains(v), let h = high {
                    high = nil
                    if let sc = Unicode.Scalar(0x10000 + ((h - 0xD800) << 10) + (v - 0xDC00)) { out.append(sc) }
                } else if let sc = Unicode.Scalar(v) { out.append(sc) }
            default: out.append(e)   // \" \\ \/
            }
            i += 2
        }
        return String(out)
    }
}
