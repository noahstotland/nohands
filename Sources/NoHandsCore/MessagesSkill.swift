import Foundation

/// The pure part of the Messages skills (plan S2): what a resolved recipient is, the bench's view of a call, and the
/// send script's result to the HUD line. The AppleScript and the URL open are in `NoHandsMac`.
///
/// A **resolved recipient** is the `recipient` field holding one handle as text: a phone number (7 to 15 digits; a
/// leading `+`, spaces, dashes, dots and brackets allowed, as in `+1 (555) 010-0199`) or an email address
/// (`emily@example.com`). Nothing else: no name, no "Name <handle>", no contact identifier. The router puts the name as
/// spoken in `recipient`; recipient resolution (C2) replaces it with the handle before the call reaches the executor.
public enum MessagesSkill {
    /// Messages' name in `AutomationAccess.bundleIDs` and the grant line.
    public static let app = "Messages"

    /// The handle in `recipient`, normalized: a phone number as its digits with a leading `+` kept
    /// (`+15550100199`), an email address lowercased. Nil for anything else, a spoken name included.
    public static func handle(_ recipient: String) -> String? {
        let s = recipient.trimmingCharacters(in: .whitespaces)
        if s.contains("@") {
            // Letters, digits and `._+-` before the @, a dotted domain after: nothing a URL or a script treats specially.
            let email = #"^[A-Za-z0-9._+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}$"#
            return s.range(of: email, options: .regularExpression) != nil ? s.lowercased() : nil
        }
        let digits = s.filter(\.isASCII).filter(\.isNumber)
        guard (7...15).contains(digits.count), s.allSatisfy({ ($0.isASCII && $0.isNumber) || " +-.()".contains($0) }),
              !s.dropFirst().contains("+") else { return nil }
        return (s.hasPrefix("+") ? "+" : "") + digits
    }

    /// What the call touches, for the bench's gate (`AssistantSpec.refusal`): `address` is the handle it goes to, nil
    /// when the recipient is not resolved (the gate refuses that, and so does the executor).
    public static func effect(_ call: SkillCall) -> SkillEffect {
        SkillEffect(skill: call.name, address: call.text("recipient").flatMap(handle))
    }

    /// The line for a recipient that is not a handle. It never guesses who was meant.
    public static func unresolvedLine(_ recipient: String) -> String {
        let name = String(recipient.trimmingCharacters(in: .whitespacesAndNewlines).filter { !$0.isNewline }.prefix(40))
        return name.isEmpty ? "say who to message: a phone number or email"
            : "don't know who \(name) is: say their phone number or email"
    }

    public static let emptyLine = "nothing to send"
    /// No enabled iMessage account, and no SMS account for a phone number.
    public static let noAccountLine = "sign in to iMessage in Messages, then say it again"
    /// A timeout may come after Messages took the message, so the line never says to try again.
    public static let timeoutLine = "Messages didn't answer: check whether it sent"
    public static let openFailedLine = "couldn't open Messages"
    public static func sentLine(_ handle: String) -> String { "sent to \(handle)" }
    public static func openedLine(_ handle: String) -> String { "opened messages with \(handle)" }
    public static func failedLine(_ code: Int) -> String { "couldn't send the message (error \(code))" }

    /// The send script's own error number when it finds no account to send with.
    public static let noAccountCode = 9001

    /// The send script's result as the skill's result. Exit 0 means Messages accepted the message, not that it was
    /// delivered.
    public static func sendOutcome(_ result: ChildResult, handle: String) -> SkillResult {
        switch result {
        case .timedOut: return .failed(timeoutLine)
        case .couldNotStart: return .failed(failedLine(-1))
        case .exited(0, _): return .done(sentLine(handle))
        case .exited(let status, let output):
            let code = AutomationAccess.errorCode(in: output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? status
            if code == AutomationAccess.deniedCode {
                return .failed(AutomationAccess.missingLine(.automation(app: app), status: .denied) ?? failedLine(code))
            }
            return .failed(code == noAccountCode ? noAccountLine : failedLine(code))
        }
    }
}
