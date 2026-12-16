import Foundation

// The three parsers are built from what is known of each app's Accessibility tree, not from dumped trees: no dump
// existed when they were written (plan C1). `nohands-cli thread-dump` writes a real tree as a fixture; correct a parser
// against it and add the fixture to `ThreadParserTests`. Each assumption a parser makes is written next to it.

/// Messages (macOS 14 and later). Assumed tree: a sidebar list of conversations on the left (cells, a table or a
/// list), and the transcript on the right: one text element per bubble (static text or a non-editable text area),
/// sometimes inside a group whose description reads "<sender>, <text>, <time>"; centered time headers ("Today 9:14");
/// delivery notes ("Delivered", "Read 9:15"); the compose field, editable, at the bottom.
/// Speaker: a description that starts with "Your" or "You," is the user; one that starts with another name gives that
/// name. Otherwise a bubble right of the transcript's middle is the user's, left of it someone else's: the thread's
/// title when the title is one person, else `SkillTurn.unknownSpeaker`.
public struct MessagesThreadParser: ThreadParsing {
    public init() {}

    static let textRoles: Set<String> = ["AXStaticText", "AXTextArea"]
    static let groupRoles: Set<String> = ["AXGroup", "AXCell"]
    static let listRoles: Set<String> = ["AXTable", "AXList", "AXOutline", "AXCell", "AXRow"]
    static let statusPrefixes = ["delivered", "read ", "read", "sent", "not delivered", "edited", "sending"]
    /// Toolbar and title bar height: nothing above it is a message.
    static let headerHeight = 56.0

    public func title(_ s: ThreadSnapshot) -> String? {
        if let t = s.windowTitle?.trimmingCharacters(in: .whitespaces), !t.isEmpty, t != "Messages" { return Self.stripTo(t) }
        // The header's "To:" field or name, when the window has no title of its own.
        let header = s.elements.filter { e in s.window.map { e.frame.maxY <= $0.y + Self.headerHeight + 10 } ?? false }
        for e in header where !e.isEditable {
            if let t = e.text ?? e.label, t.lowercased().hasPrefix("to:") { return Self.stripTo(t) }
        }
        return nil
    }

    static func stripTo(_ t: String) -> String {
        t.lowercased().hasPrefix("to:") ? String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces) : t
    }

    /// The transcript's left edge: right of a sidebar list that starts at the window's left and takes under half of it.
    static func pane(_ s: ThreadSnapshot) -> (minX: Double, maxX: Double, top: Double) {
        guard let w = s.window else {
            let xs = s.elements.map(\.frame)
            return (xs.map(\.x).min() ?? 0, xs.map(\.maxX).max() ?? 0, -Double.infinity)
        }
        let sidebar = s.elements.filter {
            listRoles.contains($0.role) && $0.frame.x <= w.x + 20 && $0.frame.width < w.width / 2 && $0.frame.width > 0
        }.map(\.frame.maxX).max()
        return (sidebar ?? w.x, w.maxX, w.y + headerHeight)
    }

    public func turns(_ s: ThreadSnapshot) -> [SkillTurn] {
        let (minX, maxX, top) = Self.pane(s)
        let mid = (minX + maxX) / 2, width = maxX - minX
        let title = self.title(s)
        let onePerson = title.map { !$0.contains(",") && !$0.contains("&") && !$0.lowercased().contains(" and ") } ?? false
        var out: [(turn: SkillTurn, frame: ThreadFrame)] = []
        var header: String?
        for e in s.elements where !e.isEditable && e.frame.x >= minX - 1 && e.frame.y >= top {
            let isGroup = Self.groupRoles.contains(e.role)
            guard Self.textRoles.contains(e.role) || isGroup else { continue }
            let described = e.label.flatMap(Self.described)
            guard let text = isGroup ? described?.text : (e.text ?? described?.text) else { continue }
            let lower = text.lowercased()
            let centered = abs(e.frame.midX - mid) < width * 0.1 && e.frame.width < width * 0.6
            if centered, ThreadText.isTime(text) { header = text; continue }
            if Self.statusPrefixes.contains(where: { lower == $0 || (lower.hasPrefix($0) && ThreadText.isTime(String(text.dropFirst($0.count)))) }) { continue }
            // A bubble's group and the text inside it are one message.
            if let last = out.last, last.frame.intersects(e.frame), last.turn.text == text || last.turn.text.contains(text) {
                if let d = described, out[out.count - 1].turn.speaker == SkillTurn.unknownSpeaker, let who = d.speaker {
                    out[out.count - 1].turn.speaker = who
                }
                continue
            }
            var speaker = described?.speaker
            if speaker == nil {
                speaker = e.frame.midX > mid ? SkillTurn.me : (onePerson ? title.map(ThreadText.someoneElse) : nil)
            }
            out.append((SkillTurn(speaker: speaker ?? SkillTurn.unknownSpeaker, time: described?.time ?? header, text: text), e.frame))
        }
        return out.map(\.turn)
    }

    /// "Emily Benchley, are we still on?, 9:14 AM": speaker, text and time. "Your iMessage, ok, 9:15 AM" is the user.
    /// Nil when the description has no comma (a plain label such as "Image").
    static func described(_ d: String) -> (speaker: String?, text: String, time: String?)? {
        var parts = d.components(separatedBy: ", ")
        guard parts.count >= 2 else { return nil }
        var time: String?
        if let last = parts.last, ThreadText.isTime(last) { time = last; parts.removeLast() }
        guard parts.count >= 2 else { return nil }
        let who = parts.removeFirst()
        let lower = who.lowercased()
        let speaker = lower == "you" || lower.hasPrefix("your ") ? SkillTurn.me : ThreadText.someoneElse(who)
        return (speaker, parts.joined(separator: ", "), time)
    }
}

/// Mail's message view and conversation view (macOS 14 and later). Assumed tree: per message, a header with the
/// sender (a "From:" label and a value, or "From: Name <address>" in one element), the date, "To:" and "Subject:"
/// lines, then the body in a web area. The conversation view repeats that per message. Turns come in screen order;
/// with Mail's "Show most recent message at top" on, that is newest first, and the reader cannot tell (not proven).
public struct MailThreadParser: ThreadParsing {
    public init() {}

    static let skippedLabels = ["to:", "cc:", "bcc:", "reply-to:", "subject:", "date:"]

    public func title(_ s: ThreadSnapshot) -> String? {
        for (i, e) in s.elements.enumerated() {
            guard let t = e.text ?? e.label else { continue }
            if t.lowercased().hasPrefix("subject:") {
                let rest = String(t.dropFirst(8)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { return rest }
                if let next = s.elements[(i + 1)...].first(where: { $0.text != nil }) { return next.text }
            }
        }
        return s.windowTitle.flatMap { $0.isEmpty ? nil : $0 }
    }

    public func turns(_ s: ThreadSnapshot) -> [SkillTurn] {
        var out: [SkillTurn] = []
        var speaker: String?
        var time: String?
        var body: [String] = []
        var bodyDepth: Int?
        var expect: String?   // the label whose value comes next: "from" or a skipped one
        func flush() {
            if !body.isEmpty { out.append(SkillTurn(speaker: speaker ?? SkillTurn.unknownSpeaker, time: time, text: body.joined(separator: " "))) }
            body = []
        }
        for e in s.elements where !e.isEditable {
            if let d = bodyDepth {
                if e.depth > d {
                    if let t = e.text, ["AXStaticText", "AXHeading", "AXLink"].contains(e.role) { body.append(t) }
                    continue
                }
                bodyDepth = nil
            }
            if e.role == "AXWebArea" { bodyDepth = e.depth; continue }
            guard let t = e.text ?? e.label else { continue }
            let lower = t.lowercased()
            if let label = expect {
                expect = nil
                if label == "from" { speaker = ThreadText.senderName(t) }
                continue
            }
            if lower == "from:" || lower == "from" { flush(); speaker = nil; time = nil; expect = "from"; continue }
            if lower.hasPrefix("from:") { flush(); time = nil; speaker = ThreadText.senderName(String(t.dropFirst(5))); continue }
            if Self.skippedLabels.contains(lower) { expect = lower; continue }
            if Self.skippedLabels.contains(where: { lower.hasPrefix($0) }) { continue }
            if time == nil, ThreadText.isTime(t) { time = t }
        }
        flush()
        return out
    }
}

/// Slack's desktop app (Electron; its tree shows once `AXManualAccessibility` is set). Assumed tree, inside the web
/// area: per message a list item with the sender as a button or link (only on the first of a run of messages by one
/// person), the time as a link ("9:14 AM"), and the text as static text; day dividers ("Today", "Monday, December
/// 14th") as headings or buttons; reactions and "2 replies" as buttons. A message with no sender shown is the one
/// above's sender, as Slack draws it. The window title is "<channel or person> - <workspace> - Slack".
public struct SlackThreadParser: ThreadParsing {
    public init() {}

    static let senderRoles: Set<String> = ["AXButton", "AXLink"]
    static let skipped = ["(edited)", "edited", "new", "reply", "replies", "view thread"]

    public func title(_ s: ThreadSnapshot) -> String? {
        // The window is "<channel or person> - <workspace> - Slack".
        guard let t = s.windowTitle else { return nil }
        let first = t.components(separatedBy: " - ").first?.trimmingCharacters(in: .whitespaces) ?? ""
        return first.isEmpty || first == "Slack" ? nil : first
    }

    public func turns(_ s: ThreadSnapshot) -> [SkillTurn] {
        // Only inside the first web area when there is one (the sidebar is outside it in Slack's tree).
        var elements = s.elements
        if let i = elements.firstIndex(where: { $0.role == "AXWebArea" }) {
            let d = elements[i].depth
            let end = elements[(i + 1)...].firstIndex(where: { $0.depth <= d }) ?? elements.endIndex
            elements = Array(elements[(i + 1)..<end])
        }
        let texts = elements.filter { !$0.isEditable && ($0.text ?? $0.label) != nil }
        var out: [SkillTurn] = []
        var current: SkillTurn?
        var lastSpeaker: String?
        var pendingSender: String?
        var day: String?
        func flush() { if let c = current, !c.text.isEmpty { out.append(c) }; current = nil }
        for (i, e) in texts.enumerated() {
            let t = (e.text ?? e.label)!
            let next = texts.indices.contains(i + 1) ? (texts[i + 1].text ?? texts[i + 1].label) : nil
            if ThreadText.isDay(t), e.role != "AXStaticText" || current == nil { flush(); day = t; continue }
            if ThreadText.isTime(t), Self.senderRoles.contains(e.role) || e.role == "AXStaticText" && current?.text.isEmpty != false {
                flush()
                let speaker = pendingSender ?? lastSpeaker
                pendingSender = nil
                lastSpeaker = speaker
                let when = day.map { "\($0) \(t)" } ?? t
                current = SkillTurn(speaker: speaker ?? SkillTurn.unknownSpeaker, time: when, text: "")
                continue
            }
            // A name has no digits: "1 reaction" and "2 replies" are buttons before a time too.
            if Self.senderRoles.contains(e.role), let next, ThreadText.isTime(next), t.count <= 60, !t.contains(where: \.isNumber) {
                flush(); pendingSender = ThreadText.someoneElse(t); continue
            }
            guard e.role == "AXStaticText", current != nil else { continue }
            if Self.skipped.contains(t.lowercased()) || t.lowercased().hasSuffix(" replies") || t.lowercased().hasSuffix(" reply") { continue }
            current!.text = current!.text.isEmpty ? t : current!.text + " " + t
        }
        flush()
        return out
    }
}
