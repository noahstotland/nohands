import Foundation

/// "dry run <command>" (NH-393): NoHands shows what the command would do and does none of it. Command mode only.
public enum DryRun {
    /// The words after a leading "dry run" (or "dry-run"), with the attention word kept in front when one is set and
    /// said first ("computer, dry run close tab" is "computer close tab"). Empty: the prefix alone. Nil when the words
    /// are not a dry run: no prefix at the start, or what follows is a stop ("dry run stop" stops, never shows).
    public static func strip(_ transcript: String, attention: AttentionGate = .off) -> String? {
        var said = transcript
        switch attention.check(transcript) {
        case .addressed(let rest): said = rest
        case .wordOnly, .notAddressed: return nil
        case .off: break
        }
        guard let rest = afterPrefix(said), !StopWords.isStop(rest) else { return nil }
        return rest.isEmpty ? rest : attention.address(rest)
    }

    /// The words after "dry run" at the very start, in their own casing; nil without the prefix.
    static func afterPrefix(_ text: String) -> String? {
        let chunks = text.split(whereSeparator: \.isWhitespace)
        let words = chunks.prefix(2).map { CommandGrammar.normalize(String($0)).joined() }
        let taken = words.first == "dry-run" || words.first == "dryrun" ? 1 : words == ["dry", "run"] ? 2 : 0
        guard taken > 0 else { return nil }
        return String(chunks.dropFirst(taken).joined(separator: " ").drop(while: { ",.!?:".contains($0) || $0 == " " }))
    }
}
