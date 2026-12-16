import Testing
import Foundation
@testable import NoHandsCore

/// A fixed clock and calendar: Wednesday 16 December 2026, 10:30 in New York, weeks starting on Sunday.
enum FixedClock {
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        c.locale = Locale(identifier: "en_US")
        c.firstWeekday = 1
        return c
    }()
    static func date(_ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: m, day: d, hour: h, minute: min))!
    }
    static let now = date(12, 16, 10, 30)
}

/// Each spoken form resolves to the day, time and window it names; words that are not a time give nothing.
@Test func spokenTimesResolveAgainstAFixedNow() {
    func d(_ m: Int, _ day: Int, _ h: Int = 0, _ min: Int = 0, year: Int = 2026) -> Date { FixedClock.date(m, day, h, min, year: year) }
    typealias P = SpokenTime.Precision
    let rows: [(String, P?, Date?, Date?, Date?)] = [
        // words, precision, at, window start, window end
        ("tomorrow at 3", .time, d(12, 17, 15, 0), nil, nil),
        ("Tomorrow at 3 p.m.", .time, d(12, 17, 15, 0), nil, nil),
        ("friday afternoon", .partOfDay, d(12, 18, 14, 0), d(12, 18, 12, 0), d(12, 18, 17, 0)),
        ("next week", .span, d(12, 20), d(12, 20), d(12, 27)),
        ("this week", .span, d(12, 16), d(12, 16), d(12, 20)),
        ("this weekend", .span, d(12, 19), d(12, 19), d(12, 21)),
        ("today", .day, d(12, 16), d(12, 16), d(12, 17)),
        ("in two hours", .time, d(12, 16, 12, 30), nil, nil),
        ("2 hours from now", .time, d(12, 16, 12, 30), nil, nil),
        ("in half an hour", .time, d(12, 16, 11, 0), nil, nil),
        ("in 3 days", .day, d(12, 19), nil, nil),
        ("the 14th at noon", .time, d(1, 14, 12, 0, year: 2027), nil, nil),
        ("tonight", .partOfDay, d(12, 16, 20, 0), d(12, 16, 18, 0), d(12, 17)),
        ("8 tonight", .time, d(12, 16, 20, 0), nil, nil),
        ("tomorrow morning", .partOfDay, d(12, 17, 9, 0), d(12, 17, 6, 0), d(12, 17, 12, 0)),
        ("at 9", .time, d(12, 17, 9, 0), nil, nil),           // 9 has passed today
        ("at 7", .time, d(12, 17, 7, 0), nil, nil),
        ("3:30 pm", .time, d(12, 16, 15, 30), nil, nil),
        ("three thirty", .time, d(12, 16, 15, 30), nil, nil),
        ("half past three", .time, d(12, 16, 15, 30), nil, nil),
        ("quarter to 4", .time, d(12, 16, 15, 45), nil, nil),
        ("4 o'clock", .time, d(12, 16, 16, 0), nil, nil),
        ("15:00", .time, d(12, 16, 15, 0), nil, nil),
        ("noon", .time, d(12, 16, 12, 0), nil, nil),
        ("midnight", .time, d(12, 17), nil, nil),
        ("december 24th", .day, d(12, 24), d(12, 24), d(12, 25)),
        ("the 24th of december", .day, d(12, 24), nil, nil),
        ("24 december", .day, d(12, 24), nil, nil),
        ("friday", .day, d(12, 18), nil, nil),
        ("wednesday", .day, d(12, 16), nil, nil),
        ("next friday", .day, d(12, 25), nil, nil),
        ("monday at 10am", .time, d(12, 21, 10, 0), nil, nil),
        ("on friday at 2", .time, d(12, 18, 14, 0), nil, nil),
        // As the router passes them on (scripts/router-eval.json).
        ("at 3 tomorrow", .time, d(12, 17, 15, 0), nil, nil),
        ("next tuesday at 9am", .time, d(12, 22, 9, 0), nil, nil),
        ("march 3rd at 2pm", .time, d(3, 3, 14, 0, year: 2027), nil, nil),
        ("tomorrow afternoon", .partOfDay, d(12, 17, 14, 0), nil, nil),
        ("4", .time, d(12, 16, 16, 0), nil, nil),
        // Not a time: nothing, never a guess.
        ("", nil, nil, nil, nil),
        ("banana", nil, nil, nil, nil),
        ("the dentist", nil, nil, nil, nil),
        ("february 30", nil, nil, nil, nil),
        ("today tomorrow", nil, nil, nil, nil),
        ("next", nil, nil, nil, nil),
        ("in a while", nil, nil, nil, nil),
        ("at 25", nil, nil, nil, nil),
        ("friday at 3 or 4", nil, nil, nil, nil),
    ]
    for (words, precision, at, start, end) in rows {
        let t = SpokenTime.parse(words, now: FixedClock.now, calendar: FixedClock.calendar)
        #expect(t?.precision == precision, "\(words)")
        if let at { #expect(t?.at == at, "\(words) at") }
        if let start { #expect(t?.start == start, "\(words) start") }
        if let end { #expect(t?.end == end, "\(words) end") }
    }
}

/// A new item: a time gets the default hour, a day alone is all day, a span is refused. A move keeps the length and,
/// for a day alone, the time of day.
@Test func spokenTimesPlaceAndMoveItems() {
    func d(_ m: Int, _ day: Int, _ h: Int = 0, _ min: Int = 0) -> Date { FixedClock.date(m, day, h, min) }
    let cal = FixedClock.calendar
    func t(_ w: String) -> SpokenTime { SpokenTime.parse(w, now: FixedClock.now, calendar: cal)! }
    #expect(t("friday at 3").newSlot(calendar: cal) == ItemSlot(start: d(12, 18, 15), end: d(12, 18, 16), allDay: false))
    #expect(t("friday").newSlot(calendar: cal) == ItemSlot(start: d(12, 18), end: d(12, 19), allDay: true))
    #expect(t("next week").newSlot(calendar: cal) == nil)

    let meeting = ItemSlot(start: d(12, 17, 10), end: d(12, 17, 11, 30), allDay: false)
    let holiday = ItemSlot(start: d(12, 17), end: d(12, 18), allDay: true)
    let reminder = ItemSlot(start: d(12, 17, 9), end: nil, allDay: false)
    let rows: [(ItemSlot, String, ItemSlot?)] = [
        (meeting, "friday", ItemSlot(start: d(12, 18, 10), end: d(12, 18, 11, 30), allDay: false)),
        (meeting, "4pm", ItemSlot(start: d(12, 16, 16), end: d(12, 16, 17, 30), allDay: false)),
        (holiday, "friday", ItemSlot(start: d(12, 18), end: d(12, 19), allDay: true)),
        (holiday, "friday at 3", ItemSlot(start: d(12, 18, 15), end: d(12, 18, 16), allDay: false)),
        (reminder, "friday", ItemSlot(start: d(12, 18, 9), end: nil, allDay: false)),
        (reminder, "next week", nil),
    ]
    for (slot, words, want) in rows { #expect(t(words).moving(slot, calendar: cal) == want, "\(words)") }
}
