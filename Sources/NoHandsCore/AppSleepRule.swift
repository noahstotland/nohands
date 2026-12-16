import Foundation

/// Sleep while a listed app is in front (NH-403, `sleepInApps`): what to do when another app comes to the front.
public enum AppSleepRule {
    public enum Change: Equatable, Sendable { case sleep, wake, none }

    /// A listed app came to the front: sleep, unless already asleep. Any other app: wake, but only when the rule put
    /// NoHands to sleep (a "go to sleep" the user said is theirs to undo). "wake up" in a listed app clears
    /// `sleptByRule`, so it stays awake until the next switch into a listed app.
    public static func change(front bundleID: String?, apps: [String], asleep: Bool, sleptByRule: Bool) -> Change {
        let listed = bundleID.map { id in apps.contains { $0.caseInsensitiveCompare(id) == .orderedSame } } ?? false
        if listed { return asleep ? .none : .sleep }
        return asleep && sleptByRule ? .wake : .none
    }

    /// The `sleepInApps` value: its strings, trimmed, without empty ones; anything else in it is skipped.
    static func apps(from raw: [Entry]?) -> [String] {
        (raw ?? []).compactMap { $0.value?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// One list entry: a string, or nil for any other JSON value.
    struct Entry: Decodable {
        let value: String?
        init(from decoder: Decoder) throws { value = try? decoder.singleValueContainer().decode(String.self) }
    }
}
