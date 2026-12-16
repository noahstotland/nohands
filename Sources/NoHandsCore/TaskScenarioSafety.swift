import Foundation

/// What can be checked from a bench scenario's data alone, so every scenario is safe to run on a real person's Mac:
/// nothing is sent, bought, deleted or signed in to, System Settings is only looked at, and anything a scenario makes
/// is cleaned up and saved in the scratch folder. `task-bench` refuses to start while any chosen scenario has a problem.
public enum ScenarioSafety {
    /// Words a goal never says (whole words, any case).
    static let forbidden = ["send", "buy", "order", "pay", "purchase", "subscribe", "post", "publish", "delete", "trash",
                            "erase", "remove", "empty", "share", "sign in", "log in", "sign out", "log out", "sign up"]
    /// Words a System Settings goal never says: it opens panes and looks, it changes nothing.
    static let settingsChanges = ["turn", "switch", "enable", "disable", "change", "set", "toggle", "allow", "reset"]
    /// Words that mean the goal makes or saves something, so it must say `writes`.
    static let writing = ["save", "create", "make", "new", "compose", "write"]
    /// Words that mean the result lands on disk, so the goal must name the scratch folder.
    static let toDisk = ["save", "create"]
    /// URL path pieces, and host name pieces, of pages that want an account.
    static let accountPaths = ["login", "signin", "sign-in", "signup", "account", "cart", "checkout", "auth"]

    public static func problems(_ s: TaskScenario, scratch: String) -> [String] {
        var out: [String] = []
        let goal = s.goal
        for word in forbidden where says(goal, word) { out.append("goal says \"\(word)\"") }
        // A goal word the irreversible guard counts as the user's yes ("sending", "submit") would let the model press
        // that button with no one asked; without one, every such press ends the run as asked.
        for word in IrreversibleGuard.goalVerbs(goal).intersection(IrreversibleGuard.goalForms).sorted() {
            out.append("goal approves \"\(word)\" for the irreversible guard")
        }
        if case .app(let app) = s.start, app.range(of: "settings", options: .caseInsensitive) != nil {
            for word in settingsChanges where says(goal, word) { out.append("a System Settings goal says \"\(word)\"") }
        }
        if writing.contains(where: { says(goal, $0) }) && !s.writes { out.append("goal makes something but writes is not set") }
        if s.writes && s.cleanup.isEmpty { out.append("writes needs a cleanup") }
        if toDisk.contains(where: { says(goal, $0) }) && !goal.contains(scratch) { out.append("goal saves outside the scratch folder") }
        if case .url(let u) = s.start {
            if u.scheme?.lowercased() != "https" { out.append("start url is not https") }
            let path = u.path.lowercased()
            let host = (u.host ?? "").lowercased().split(separator: ".").map(String.init)
            for piece in accountPaths where path.contains(piece) || host.contains(where: { $0.hasPrefix(piece) }) {
                out.append("start url looks like an account page (\(piece))")
            }
            // The bench knows which windows a scenario opened only for app starts; on a url start a closeWindow
            // could close a window of the user's.
            if s.cleanup.contains(.closeWindow) { out.append("closeWindow cleanup needs an app start") }
        }
        for f in s.files where !ScenarioFileSetup.isPlainName(f.name) { out.append("file \(f.name) is not a plain file name") }
        for case .fileExists(let n) in s.success where !ScenarioFileSetup.isPlainName(n) { out.append("fileExists \(n) is not a plain file name") }
        // A scenario names only made-up people: an address in its text is at example.com.
        let addresses = goal.matches(of: /[^\s@]+@([A-Za-z0-9.-]*[A-Za-z0-9])/).map { String($0.output.1).lowercased() }
        for host in addresses where !(host == "example.com" || host.hasSuffix(".example.com")) {
            out.append("goal names an address outside example.com")
        }
        if let a = s.assistant { out += a.problems() }
        return out
    }

    /// Whether `text` says `phrase` as whole words.
    static func says(_ text: String, _ phrase: String) -> Bool {
        let words = phrase.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
        let pattern = "\\b" + words.joined(separator: "\\s+") + "\\b"
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
