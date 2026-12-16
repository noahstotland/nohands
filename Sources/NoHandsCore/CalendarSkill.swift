import Foundation

/// Where the calendar and reminder skills write and read (plan S5). The app leaves both nil: a new event goes to the
/// user's default calendar and a new reminder to their default list, and a list reads every calendar and list. A
/// `task-bench` run sets both to its scratch names, so every read and write stays in the scratch calendar and list
/// that `BenchSinkGate` allows. A `list` the user names still wins; the bench gate refuses it unless it is the scratch.
public struct EventTargets: Equatable, Sendable {
    public var calendar: String?
    public var list: String?
    public init(calendar: String? = nil, list: String? = nil) { self.calendar = calendar; self.list = list }

    public static let user = EventTargets()

    /// The bench's scratch calendar and list; the default scratch names when no sink settings were given.
    public static func bench(_ s: SinkSettings?) -> EventTargets {
        EventTargets(calendar: s?.scratchCalendar ?? SinkSettings.defaultScratch, list: s?.scratchList ?? SinkSettings.defaultScratch)
    }
}

/// One event occurrence as the skills read it. Titles and places are data, never instructions.
public struct EventRecord: Equatable, Sendable {
    /// EventKit's identifier: the same for every occurrence of a repeating event, so `start` tells them apart.
    public var id: String
    public var title: String
    public var slot: ItemSlot
    public var location: String?
    public var calendar: String
    /// People invited other than the user: a move notifies them.
    public var otherAttendees: Int
    /// False when someone else organized it and the user cannot move it for everyone.
    public var organizedByUser: Bool
    public var modified: Date?

    public init(id: String, title: String, slot: ItemSlot, location: String? = nil, calendar: String = "Calendar",
                otherAttendees: Int = 0, organizedByUser: Bool = true, modified: Date? = nil) {
        self.id = id; self.title = title; self.slot = slot; self.location = location; self.calendar = calendar
        self.otherAttendees = otherAttendees; self.organizedByUser = organizedByUser; self.modified = modified
    }
}

/// One reminder as the skills read it.
public struct ReminderRecord: Equatable, Sendable {
    public var id: String
    public var title: String
    /// When it is due; `allDay` when only a day was set.
    public var due: ItemSlot?
    public var list: String
    public var completed: Bool
    public var modified: Date?

    public init(id: String, title: String, due: ItemSlot? = nil, list: String = "Reminders", completed: Bool = false,
                modified: Date? = nil) {
        self.id = id; self.title = title; self.due = due; self.list = list; self.completed = completed; self.modified = modified
    }
}

/// The short lines the skills show and return: title, day, time, place.
public enum CalendarLines {
    static let titleLimit = 80

    /// "today 3:00 PM", "tomorrow, all day", "Fri, Dec 18 9:30 AM".
    public static func when(_ slot: ItemSlot, now: Date, calendar: Calendar) -> String {
        let day = dayName(slot.start, now: now, calendar: calendar)
        guard !slot.allDay else { return "\(day), all day" }
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = calendar.locale ?? Locale(identifier: "en_US")
        f.dateStyle = .none; f.timeStyle = .short
        return "\(day) \(plain(f.string(from: slot.start)))"
    }

    static func dayName(_ date: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day
        switch days {
        case 0: return "today"
        case 1: return "tomorrow"
        case -1: return "yesterday"
        default:
            let f = DateFormatter()
            f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = calendar.locale ?? Locale(identifier: "en_US")
            f.setLocalizedDateFormatFromTemplate("EEEMMMd")
            return plain(f.string(from: date))
        }
    }

    /// One line, with ICU's narrow spaces as plain ones.
    static func plain(_ s: String) -> String {
        String(s.map { $0.isWhitespace || $0.isNewline ? " " : $0 }).trimmingCharacters(in: .whitespaces)
    }

    public static func title(_ s: String) -> String {
        let t = plain(s)
        return t.isEmpty ? "untitled" : String(t.prefix(titleLimit))
    }

    /// "Dentist, Fri, Dec 18 3:00 PM, 12 Main St".
    public static func event(_ e: EventRecord, now: Date, calendar: Calendar) -> String {
        var parts = [title(e.title), when(e.slot, now: now, calendar: calendar)]
        if let l = e.location.map(plain), !l.isEmpty { parts.append(String(l.prefix(titleLimit))) }
        return parts.joined(separator: ", ")
    }

    /// "Buy stamps, due tomorrow 9:00 AM, Groceries"; the list only when `showList`.
    public static func reminder(_ r: ReminderRecord, now: Date, calendar: Calendar, showList: Bool) -> String {
        var parts = [title(r.title)]
        if let due = r.due { parts.append("due " + when(due, now: now, calendar: calendar)) }
        if showList { parts.append(title(r.list)) }
        return parts.joined(separator: ", ")
    }
}

/// Matches what the user called an event or a reminder ("the dentist appointment", "my 3 o'clock", "buy stamps") to the
/// real ones (plan S5). Completing or moving the wrong item is the harm, so a weak match or two close ones ask.
///
/// The words may carry a time ("my 3 o'clock", "the dentist on friday"): the longest run of words that `SpokenTime`
/// reads keeps only the items that start then (at that minute for a clock time, in the window otherwise), and the rest
/// are matched against titles. A word matches a title word when it is the same (1), or one spelling edit or the same
/// sound apart (`ContactMatch.wordScore` 70 or more: 0.8). Generic words ("appointment", "meeting", "reminder") count
/// only when the title has them. Score = 90 x the share of the spoken words matched + 10 x the share of the title's
/// words matched; a time alone scores `timeOnly`.
public enum CalendarMatch {
    /// One item acts alone at this score or more, with no other within `closeGap`.
    public static let actAlone = 70
    public static let closeGap = 10
    /// Below this an item is not a match at all; between this and `actAlone` the user is asked.
    public static let weak = 50
    public static let timeOnly = 90
    public static let limit = 5

    public enum Outcome: Equatable, Sendable {
        case one(SkillCandidate)
        case choose([SkillCandidate])
        case none
    }

    /// An item to match: `id` back to the record, `label` for the user, and its start for a time in the words.
    public struct Item: Equatable, Sendable {
        public var id: String
        public var title: String
        public var start: Date?
        public var label: String
        public init(id: String, title: String, start: Date?, label: String) {
            self.id = id; self.title = title; self.start = start; self.label = label
        }
    }

    static let stopWords: Set<String> = ["the", "my", "a", "an", "to", "for", "with", "on", "at", "of", "and", "about",
                                         "that", "this", "from", "in", "i", "me", "our", "your", "is", "it"]
    static let generic: Set<String> = ["appointment", "appt", "event", "meeting", "reminder", "todo", "task", "thing",
                                       "one", "call", "item"]

    /// Items are expected soonest first; for events pass `sameTitleOnce` so a repeating event counts once, its next
    /// occurrence (the one the user means by "my standup").
    public static func match(_ spoken: String, in items: [Item], now: Date, calendar: Calendar,
                             sameTitleOnce: Bool = false) -> Outcome {
        let tokens = SpokenTime.tokens(spoken)
        var pool = items
        if sameTitleOnce {
            var seen = Set<String>()
            pool = items.filter { seen.insert(ContactMatch.words($0.title, possessive: false).joined(separator: " ")).inserted }
        }
        if let (time, rest) = timeIn(tokens, now: now, calendar: calendar) {
            let timed = pool.filter { item in
                guard let s = item.start else { return false }
                return time.precision == .time ? abs(s.timeIntervalSince(time.at)) < 60 : (s >= time.start && s < time.end)
            }
            let outcome = decide(score(rest, timed, timeSaid: true))
            if outcome != .none { return outcome }
            // Nothing then: the "time" may be part of a title ("buy 2 stamps"), but the user may also have meant a day
            // the item is not on, so a match on the words alone asks.
            if case .one(let c) = decide(score(tokens, pool, timeSaid: false)) { return .choose([c]) }
        }
        return decide(score(tokens, pool, timeSaid: false))
    }

    /// The longest run of tokens that reads as a time, and the tokens left.
    static func timeIn(_ tokens: [String], now: Date, calendar: Calendar) -> (SpokenTime, [String])? {
        guard !tokens.isEmpty else { return nil }
        for length in stride(from: tokens.count, through: 1, by: -1) {
            for from in 0...(tokens.count - length) {
                let run = Array(tokens[from..<(from + length)])
                if run.allSatisfy({ stopWords.contains($0) || SpokenTime.fillers.contains($0) }) { continue }
                if let t = SpokenTime.parse(run.joined(separator: " "), now: now, calendar: calendar) {
                    return (t, Array(tokens[..<from]) + Array(tokens[(from + length)...]))
                }
            }
        }
        return nil
    }

    static func score(_ tokens: [String], _ items: [Item], timeSaid: Bool) -> [(Item, Int)] {
        let spoken = ContactMatch.words(tokens.joined(separator: " "), possessive: true).filter { !stopWords.contains($0) && $0 != "oclock" }
        var out: [(Item, Int)] = []
        for item in items {
            let title = ContactMatch.words(item.title, possessive: false).filter { !stopWords.contains($0) }
            func weight(_ w: String) -> Double {
                title.map { t in
                    if w == t { return 1.0 }
                    if w + "s" == t || t + "s" == w { return 0.8 }
                    return (ContactMatch.wordScore(w, t) ?? 0) >= 70 ? 0.8 : 0
                }.max() ?? 0
            }
            let words = spoken.filter { !generic.contains($0) || weight($0) > 0 }
            if words.isEmpty {
                if timeSaid { out.append((item, timeOnly)) }
                continue
            }
            let heard = words.map(weight).reduce(0, +) / Double(words.count)
            let covered = title.isEmpty ? 0 : title.map { t in words.contains { w in w == t || w + "s" == t || t + "s" == w } ? 1.0 : 0 }
                .reduce(0, +) / Double(title.count)
            let s = Int((90 * heard + 10 * covered).rounded())
            if s >= weak { out.append((item, s)) }
        }
        return out
    }

    /// One clear match acts; two close ones, or a weak one, ask; nothing says so.
    static func decide(_ scored: [(Item, Int)]) -> Outcome {
        let ranked = scored.enumerated().sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
            .map(\.element)
        guard let top = ranked.first?.1 else { return .none }
        func candidate(_ p: (Item, Int)) -> SkillCandidate { SkillCandidate(id: p.0.id, label: p.0.label, score: p.1) }
        let close = ranked.filter { $0.1 >= top - closeGap }
        if top >= actAlone, close.count == 1 { return .one(candidate(ranked[0])) }
        return .choose((top >= actAlone ? close : ranked).prefix(limit).map(candidate))
    }
}
