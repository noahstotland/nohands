import Foundation

/// A day or a time as the user said it ("tomorrow at 3", "friday afternoon", "next week", "in two hours", "the 14th at
/// noon", "tonight"), resolved against a fixed now and calendar (plan S5). Pure: the calendar skills pass
/// `Calendar.current` and the clock; tests pass fixed ones.
///
/// Words that are not a time give nil, and the skill says `notATimeLine`: a date is never guessed from a word it does
/// not know. The forms:
/// - a day: today, tonight, tomorrow, the day after tomorrow, yesterday, a weekday ("friday" is the next one, today
///   counting; "next friday" is the one in next week), "the 14th", "december 14", "14 december", "in three days".
/// - a time: "at 3", "3 pm", "3:30", "three thirty", "half past three", "quarter to 4", "noon", "midnight", "15:00",
///   "in two hours", "in half an hour". An hour with no am or pm is 7 to 11 in the morning and 12 to 6 in the afternoon,
///   unless a part of the day says otherwise ("8 tonight"). A time with no day is today, or tomorrow once it has passed.
/// - a part of a day: morning, afternoon, evening, night, tonight ("friday afternoon", "this evening").
/// - a span, for a list only: this week, next week, this weekend, next weekend.
public struct SpokenTime: Equatable, Sendable {
    public enum Precision: String, Equatable, Sendable {
        /// A clock time, or a time from now ("in two hours").
        case time
        /// Part of a day: "friday afternoon", "tonight".
        case partOfDay
        /// A whole day with no time: "tomorrow", "the 14th".
        case day
        /// More than one day: "this week". Names no day, so nothing is created or moved to it.
        case span
    }

    public var precision: Precision
    /// Where a new or moved item goes: the time said, the part of the day's usual hour, the day's start, or the span's.
    public var at: Date
    /// The window the words name, for a list: `start` up to, not including, `end`.
    public var start: Date
    public var end: Date

    public init(precision: Precision, at: Date, start: Date, end: Date) {
        self.precision = precision; self.at = at; self.start = start; self.end = end
    }

    /// A new event with only a start said lasts one hour; a time in a list looks at the hour that follows it.
    public static let defaultLength: TimeInterval = 3600
    public static let notATimeLine = "didn't catch when: say a day and a time"

    /// The slot a new item takes: a time, or a whole day when no time was said. Nil for a span ("next week"), which names
    /// no day. A new event at a time lasts `defaultLength`.
    public func newSlot(calendar: Calendar) -> ItemSlot? {
        switch precision {
        case .time, .partOfDay: ItemSlot(start: at, end: at.addingTimeInterval(Self.defaultLength), allDay: false)
        case .day: ItemSlot(start: start, end: end, allDay: true)
        case .span: nil
        }
    }

    /// `slot` moved to these words. A time or a part of a day sets the start and keeps the length (an all-day item
    /// becomes `defaultLength` long). A day alone keeps the time of day, or stays all day. Nil for a span.
    public func moving(_ slot: ItemSlot, calendar: Calendar) -> ItemSlot? {
        let length = slot.end.map { $0.timeIntervalSince(slot.start) }
        switch precision {
        case .span: return nil
        case .time, .partOfDay:
            let l = slot.allDay ? Self.defaultLength : (length ?? Self.defaultLength)
            return ItemSlot(start: at, end: slot.end == nil ? nil : at.addingTimeInterval(l), allDay: false)
        case .day:
            let timeOfDay = slot.allDay ? DateComponents()
                : calendar.dateComponents([.hour, .minute], from: calendar.startOfDay(for: slot.start), to: slot.start)
            let newStart = calendar.date(byAdding: timeOfDay, to: start) ?? start
            return ItemSlot(start: newStart, end: length.map { newStart.addingTimeInterval($0) }, allDay: slot.allDay)
        }
    }

    // MARK: Parsing

    /// The words as a time, or nil when they are not one (or are empty).
    public static func parse(_ words: String, now: Date, calendar: Calendar) -> SpokenTime? {
        var p = Parser(tokens: tokens(words), now: now, cal: calendar)
        return p.run()
    }

    /// Lowercase tokens: "3pm" and "3:30pm" split from their "pm", "p.m." and "a m" joined, "o'clock" one word, a
    /// possessive dropped ("friday's"), hyphens split ("twenty-first").
    static func tokens(_ text: String) -> [String] {
        var s = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        for (a, b) in [("o'clock", " oclock "), ("o’clock", " oclock "), ("o clock", " oclock "), ("a.m.", " am "),
                       ("p.m.", " pm "), ("a.m", " am "), ("p.m", " pm "), ("’s", ""), ("'s", "")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        var out: [String] = []
        for raw in s.split(whereSeparator: { " ,-?!;/".contains($0) || $0.isNewline }) {
            var w = String(raw).trimmingCharacters(in: CharacterSet(charactersIn: ".()\"'"))
            if w.isEmpty { continue }
            // "3pm", "3:30am"
            for suffix in ["am", "pm"] where w.count > 2 && w.hasSuffix(suffix) && w.dropLast(2).allSatisfy({ $0.isNumber || $0 == ":" }) {
                out.append(String(w.dropLast(2))); w = suffix
            }
            out.append(w)
        }
        // "a m" and "p m" as the recognizer may write them.
        var joined: [String] = []
        var i = 0
        while i < out.count {
            if i + 1 < out.count, ["a", "p"].contains(out[i]), out[i + 1] == "m", i > 0, isClockToken(out[i - 1]) {
                joined.append(out[i] + "m"); i += 2; continue
            }
            joined.append(out[i]); i += 1
        }
        return joined
    }

    static func isClockToken(_ t: String) -> Bool {
        t.first?.isNumber == true || NumberWords.isNumeral(t) || t == "oclock"
    }

    enum Part: Equatable {
        case morning, afternoon, evening, night
        /// The window in hours, and the hour a new item takes.
        var hours: (from: Int, to: Int, at: Int) {
            switch self {
            case .morning: (6, 12, 9)
            case .afternoon: (12, 17, 14)
            case .evening: (17, 22, 18)
            case .night: (18, 24, 20)
            }
        }
        var isAfterNoon: Bool { self != .morning }
    }

    enum Span: Equatable { case week(next: Bool), weekend(next: Bool) }

    static let weekdays: [String: Int] = [
        "sunday": 1, "sun": 1, "monday": 2, "mon": 2, "tuesday": 3, "tue": 3, "tues": 3, "wednesday": 4, "wed": 4,
        "thursday": 5, "thu": 5, "thur": 5, "thurs": 5, "friday": 6, "fri": 6, "saturday": 7, "sat": 7,
    ]
    static let months: [String: Int] = [
        "january": 1, "jan": 1, "february": 2, "feb": 2, "march": 3, "mar": 3, "april": 4, "apr": 4, "may": 5, "june": 6,
        "jun": 6, "july": 7, "jul": 7, "august": 8, "aug": 8, "september": 9, "sep": 9, "sept": 9, "october": 10, "oct": 10,
        "november": 11, "nov": 11, "december": 12, "dec": 12,
    ]
    static let ordinalWords: [String: Int] = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9,
        "tenth": 10, "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14, "fifteenth": 15, "sixteenth": 16,
        "seventeenth": 17, "eighteenth": 18, "nineteenth": 19, "twentieth": 20, "thirtieth": 30,
    ]
    static let fillers: Set<String> = ["at", "on", "by", "for", "around", "about", "the", "of", "um", "uh", "this", "coming",
                                       "from", "until", "till", "due"]
    static let units: [String: (Calendar.Component, Int)] = [
        "minute": (.minute, 1), "minutes": (.minute, 1), "min": (.minute, 1), "mins": (.minute, 1),
        "hour": (.hour, 1), "hours": (.hour, 1), "hr": (.hour, 1), "hrs": (.hour, 1),
        "day": (.day, 1), "days": (.day, 1), "week": (.day, 7), "weeks": (.day, 7),
    ]

    /// "14th", "fourteenth", "twenty first": a day of the month and how many tokens it took.
    static func ordinal(_ t: [String], _ i: Int) -> (Int, Int)? {
        guard i < t.count else { return nil }
        let w = t[i]
        if let n = ordinalWords[w] { return (n, 1) }
        if (w == "twenty" || w == "thirty"), i + 1 < t.count, let u = ordinalWords[t[i + 1]], u < 10 {
            return ((w == "twenty" ? 20 : 30) + u, 2)
        }
        for suffix in ["st", "nd", "rd", "th"] where w.hasSuffix(suffix) {
            if let n = Int(w.dropLast(2)), (1...31).contains(n) { return (n, 1) }
        }
        return nil
    }

    private struct Parser {
        let t: [String]
        let now: Date
        let cal: Calendar
        var i = 0
        var dayOffset: Int?
        var weekday: (day: Int, next: Bool)?
        var monthDay: (month: Int?, day: Int)?
        var part: Part?
        /// Minutes after the day's midnight (midnight itself is 24 * 60), and whether am or pm was said.
        var clock: (hour: Int, minute: Int, meridiem: String?)?
        var relative: (Calendar.Component, Int)?
        var span: Span?
        var modifierNext = false
        var failed = false

        init(tokens: [String], now: Date, cal: Calendar) { t = tokens; self.now = now; self.cal = cal }

        /// A slot said twice ("today tomorrow") is not a time.
        mutating func once(_ taken: Bool) { if taken { failed = true } }

        func peek(_ k: Int = 0) -> String? { i + k >= 0 && i + k < t.count ? t[i + k] : nil }

        mutating func run() -> SpokenTime? {
            guard !t.isEmpty else { return nil }
            while i < t.count, !failed { step() }
            return failed ? nil : build()
        }

        mutating func step() {
            let w = t[i]
            switch w {
            case "next":
                modifierNext = true; i += 1; return
            case "today": once(dayOffset != nil); dayOffset = 0; i += 1
            case "tonight": once(dayOffset != nil); dayOffset = 0; once(part != nil); part = .night; i += 1
            case "tomorrow", "tmrw": once(dayOffset != nil); dayOffset = 1; i += 1
            case "yesterday": once(dayOffset != nil); dayOffset = -1; i += 1
            case "day" where peek(1) == "after" && peek(2) == "tomorrow": once(dayOffset != nil); dayOffset = 2; i += 3
            case "morning": once(part != nil); part = .morning; i += 1
            case "afternoon": once(part != nil); part = .afternoon; i += 1
            case "evening": once(part != nil); part = .evening; i += 1
            case "night": once(part != nil); part = .night; i += 1
            case "noon", "midday": once(clock != nil); clock = (12, 0, "pm"); i += 1
            case "midnight": once(clock != nil); clock = (24, 0, nil); i += 1
            case "now" where peek(-1) != "from": once(relative != nil); relative = (.minute, 0); i += 1
            case "week": once(span != nil); span = .week(next: modifierNext); modifierNext = false; i += 1
            case "weekend": once(span != nil); span = .weekend(next: modifierNext); modifierNext = false; i += 1
            case "in" where peek(1) != "the": inRelative()
            case "in": i += 1
            case "half" where peek(1) == "past": i += 2; minutesPast(30)
            case "quarter" where peek(1) == "past": i += 2; minutesPast(15)
            case "quarter" where peek(1) == "to": i += 2; minutesPast(-15)
            case "later" where relative != nil, "now" where peek(-1) == "from": i += 1
            default:
                if let d = weekdays[w] { once(weekday != nil); weekday = (d, modifierNext); modifierNext = false; i += 1; return }
                if let m = months[w] { month(m); return }
                if let (d, n) = SpokenTime.ordinal(t, i) {
                    i += n
                    // "the 14th of december"
                    var month: Int?
                    if peek() == "of", let m = peek(1).flatMap({ months[$0] }) { month = m; i += 2 }
                    else if let m = peek().flatMap({ months[$0] }) { month = m; i += 1 }
                    once(monthDay != nil); monthDay = (month, d); return
                }
                if SpokenTime.isClockToken(w), w != "oclock" { number(); return }
                if SpokenTime.fillers.contains(w) { i += 1; return }
                failed = true
            }
            modifierNext = false
        }

        /// "december 14", "december 14th", "december the 14th".
        mutating func month(_ m: Int) {
            i += 1
            if peek() == "the" { i += 1 }
            if let (d, n) = SpokenTime.ordinal(t, i) { i += n; once(monthDay != nil); monthDay = (m, d); return }
            if let w = peek(), let d = Int(w), (1...31).contains(d) { i += 1; once(monthDay != nil); monthDay = (m, d); return }
            if let w = peek(), NumberWords.isNumeral(w), let (d, rest) = NumberWords.leadingNumber(in: Array(t[i...].prefix(2))),
               (1...31).contains(d) {
                i += min(2, t.count - i) - rest.count; once(monthDay != nil); monthDay = (m, d); return
            }
            failed = true
        }

        /// "in two hours", "in an hour", "in 3 days", "in a week".
        mutating func inRelative() {
            i += 1
            if peek() == "half", peek(1) == "an", peek(2) == "hour" { once(relative != nil); relative = (.minute, 30); i += 3; return }
            var n: Int?
            if peek() == "a" || peek() == "an" { n = 1; i += 1 }
            else if let (v, used) = count() { n = v; i += used }
            guard let n, let w = peek(), let (unit, mult) = SpokenTime.units[w] else { failed = true; return }
            i += 1
            once(relative != nil); relative = (unit, n * mult)
        }

        /// A cardinal at `i` from number tokens only (digits or number words, never a homophone like "to").
        func count() -> (Int, Int)? {
            var run: [String] = []
            var k = i
            while k < t.count, t[k].allSatisfy(\.isNumber) || (NumberWords.isNumeral(t[k]) && !t[k].contains(":")) {
                run.append(t[k]); k += 1
            }
            guard !run.isEmpty, let (v, rest) = NumberWords.leadingNumber(in: run) else { return nil }
            return (v, run.count - rest.count)
        }

        /// After "half past", "quarter to": the hour, then the clock.
        mutating func minutesPast(_ minutes: Int) {
            guard let (h, used) = count(), (1...12).contains(h) else { failed = true; return }
            i += used
            let hour = minutes < 0 ? h - 1 : h
            once(clock != nil); clock = (hour == 0 ? 12 : hour, (minutes + 60) % 60, nil)
            meridiem()
        }

        /// A number that is not a day of the month: "3", "3:30", "three thirty", "ten oh five", "1500", "4 days" after
        /// "in" is handled there, "ten past three", "14 december".
        mutating func number() {
            let w = t[i]
            if w.contains(":") {
                let parts = w.split(separator: ":")
                guard parts.count == 2, let h = Int(parts[0]), parts[1].count == 2, let m = Int(parts[1]), m < 60 else {
                    failed = true; return
                }
                i += 1
                once(clock != nil); clock = (h, m, nil); meridiem(); return
            }
            if w.count >= 3, w.count <= 4, let v = Int(w) {
                i += 1
                once(clock != nil); clock = (v / 100, v % 100, nil); if v % 100 >= 60 { failed = true }; meridiem(); return
            }
            guard let (first, used) = count() else { failed = true; return }
            // "14 december", "14 of december"
            if let m = peek(used).flatMap({ months[$0] }) ?? (peek(used) == "of" ? peek(used + 1).flatMap { months[$0] } : nil) {
                i += used + (peek(used) == "of" ? 2 : 1)
                once(monthDay != nil); monthDay = (m, first); return
            }
            // "10 past 3", "10 to 4"
            if let link = peek(used), link == "past" || link == "to" {
                let save = i
                i += used + 1
                if let (h, u2) = count(), (1...12).contains(h), first < 60 {
                    i += u2
                    let hour = link == "to" ? (h == 1 ? 12 : h - 1) : h
                    once(clock != nil); clock = (hour, link == "to" ? 60 - first : first, nil); meridiem(); return
                }
                i = save
            }
            // "two hours from now", "3 days later"
            if let u = peek(used), let (unit, mult) = SpokenTime.units[u] {
                i += used + 1
                once(relative != nil); relative = (unit, first * mult); return
            }
            // "three thirty", "ten oh five": an hour, then its minutes.
            let tokensUsed = used
            var hour = first, minute = 0
            if tokensUsed > 1 {
                // leadingNumber took "three thirty" as one number only when it is one ("twenty three"): read an hour then minutes.
                let run = Array(t[i..<(i + tokensUsed)])
                if let h = NumberWords.parse([run[0]]), h <= 12, let m = NumberWords.parse(Array(run[1...])), m < 60 {
                    hour = h; minute = m
                }
            }
            i += tokensUsed
            if minute == 0, peek() == "oh", let w2 = peek(1), let m = NumberWords.parse([w2]), m < 10 { minute = m; i += 2 }
            else if minute == 0, tokensUsed == 1, let (m, u) = count(), m < 60, m >= 10 { minute = m; i += u }
            once(clock != nil); clock = (hour, minute, nil)
            meridiem()
        }

        /// "am", "pm", "oclock", "in the morning" after a clock time.
        mutating func meridiem() {
            while let w = peek() {
                if w == "am" || w == "pm" {
                    if let c = clock { clock = (c.hour, c.minute, w) }
                    i += 1
                } else if w == "oclock" { i += 1 } else { return }
            }
        }

        func startOfToday() -> Date { cal.startOfDay(for: now) }
        func day(_ offset: Int, from d: Date? = nil) -> Date? { cal.date(byAdding: .day, value: offset, to: d ?? startOfToday()) }

        enum Named { case none, day(Date), invalid }

        /// The named day's midnight; invalid when two days were named or the date does not exist.
        func namedDay() -> Named {
            let count = [dayOffset != nil, weekday != nil, monthDay != nil].filter { $0 }.count
            if count > 1 { return .invalid }
            func found(_ d: Date?) -> Named { d.map { .day($0) } ?? .invalid }
            let today = startOfToday()
            if let dayOffset { return found(day(dayOffset)) }
            if let weekday {
                let todayWD = cal.component(.weekday, from: today)
                if weekday.next {
                    guard let nextWeek = cal.dateInterval(of: .weekOfYear, for: now)?.end else { return .invalid }
                    let wd0 = cal.component(.weekday, from: nextWeek)
                    return found(day((weekday.day - wd0 + 7) % 7, from: nextWeek))
                }
                return found(day((weekday.day - todayWD + 7) % 7))
            }
            if let monthDay {
                let y = cal.component(.year, from: today), m = cal.component(.month, from: today)
                func make(_ y: Int, _ m: Int) -> Date? {
                    let c = DateComponents(year: y, month: m, day: monthDay.day)
                    guard c.isValidDate(in: cal), let d = cal.date(from: c) else { return nil }
                    return d
                }
                if let month = monthDay.month {
                    if let d = make(y, month), d >= today { return .day(d) }
                    return found(make(y + 1, month))
                }
                if let d = make(y, m), d >= today { return .day(d) }
                return found(make(m == 12 ? y + 1 : y, m == 12 ? 1 : m + 1))
            }
            return .none
        }

        func build() -> SpokenTime? {
            if modifierNext { return nil }
            let named: Date?
            switch namedDay() {
            case .invalid: return nil
            case .day(let d): named = d
            case .none: named = nil
            }
            let anyDay = named != nil
            if let span {
                guard !anyDay, part == nil, clock == nil, relative == nil else { return nil }
                return spanTime(span)
            }
            if let (unit, n) = relative {
                if unit == .day {
                    guard !anyDay, let d = day(n) else { return nil }
                    return at(day: d, said: true)
                }
                guard !anyDay, part == nil, clock == nil, let at = cal.date(byAdding: unit, value: n, to: now) else { return nil }
                let rounded = Date(timeIntervalSinceReferenceDate: (at.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
                return SpokenTime(precision: .time, at: rounded, start: rounded, end: rounded.addingTimeInterval(SpokenTime.defaultLength))
            }
            return at(day: named ?? startOfToday(), said: anyDay)
        }

        /// The day with the clock or part said, if any.
        func at(day d: Date, said: Bool) -> SpokenTime? {
            if let clock {
                guard var minutes = clockMinutes(clock) else { return nil }
                var base = d
                if minutes == 24 * 60 { minutes = 0; base = day(1, from: d) ?? d }
                guard var at = cal.date(byAdding: .minute, value: minutes, to: base) else { return nil }
                // A time with no day said is the next one: today, or tomorrow once it has passed.
                if !said, at < now, clock.hour != 24 { at = cal.date(byAdding: .day, value: 1, to: at) ?? at }
                return SpokenTime(precision: .time, at: at, start: at, end: at.addingTimeInterval(SpokenTime.defaultLength))
            }
            if let part {
                let h = part.hours
                guard let s = cal.date(byAdding: .hour, value: h.from, to: d), let e = cal.date(byAdding: .hour, value: h.to, to: d),
                      let a = cal.date(byAdding: .hour, value: h.at, to: d) else { return nil }
                return SpokenTime(precision: .partOfDay, at: a, start: s, end: e)
            }
            guard said, let e = day(1, from: d) else { return nil }
            return SpokenTime(precision: .day, at: d, start: d, end: e)
        }

        /// Minutes after midnight, with am, pm or the part of day deciding the half; 7 to 11 alone are morning hours.
        func clockMinutes(_ c: (hour: Int, minute: Int, meridiem: String?)) -> Int? {
            var h = c.hour
            guard (0...24).contains(h), (0..<60).contains(c.minute) else { return nil }
            if h == 24 { return c.minute == 0 ? 24 * 60 : nil }
            switch c.meridiem {
            case "am"?: guard (1...12).contains(h) else { return nil }; if h == 12 { h = 0 }
            case "pm"?: guard (1...12).contains(h) else { return nil }; if h < 12 { h += 12 }
            default:
                if let part, h < 12 {
                    if part.isAfterNoon, !(part == .night && h == 12) { h += 12 }
                } else if h >= 1, h <= 6 {
                    h += 12
                }
            }
            return h * 60 + c.minute
        }

        func spanTime(_ s: Span) -> SpokenTime? {
            let today = startOfToday()
            switch s {
            case .week(let next):
                guard let week = cal.dateInterval(of: .weekOfYear, for: now) else { return nil }
                if !next { return SpokenTime(precision: .span, at: today, start: today, end: week.end) }
                guard let end = day(7, from: week.end) else { return nil }
                return SpokenTime(precision: .span, at: week.end, start: week.end, end: end)
            case .weekend(let next):
                let wd = cal.component(.weekday, from: today)
                // This weekend's Saturday: yesterday on a Sunday, else the coming one (today on a Saturday).
                guard var sat = day(wd == 1 ? -1 : 7 - wd) else { return nil }
                if next { sat = day(7, from: sat) ?? sat }
                guard let end = day(2, from: sat) else { return nil }
                let start = max(sat, today)
                return SpokenTime(precision: .span, at: start, start: start, end: end)
            }
        }
    }
}

/// When an event or reminder is: a start, an end (nil for a reminder), and whether it takes the whole day.
public struct ItemSlot: Equatable, Sendable {
    public var start: Date
    public var end: Date?
    public var allDay: Bool
    public init(start: Date, end: Date?, allDay: Bool) { self.start = start; self.end = end; self.allDay = allDay }
}
