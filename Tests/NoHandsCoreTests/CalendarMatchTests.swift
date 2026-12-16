import Testing
import Foundation
@testable import NoHandsCore

/// One clear match acts; two close ones or a weak one ask; nothing matching says so. Both sides of the threshold: the
/// wrong event moved or the wrong reminder checked off is the bug that hurts.
@Test func spokenItemsMatchOneAskOrNone() {
    func d(_ m: Int, _ day: Int, _ h: Int = 0, _ min: Int = 0) -> Date { FixedClock.date(m, day, h, min, year: m == 1 ? 2027 : 2026) }
    func item(_ id: String, _ title: String, _ start: Date? = nil) -> CalendarMatch.Item {
        CalendarMatch.Item(id: id, title: title, start: start, label: title)
    }
    let events = [
        item("s@17", "Team standup", d(12, 17, 9, 30)), item("lunch", "Lunch with Sam", d(12, 17, 12)),
        item("dentist", "Dentist", d(12, 18, 15)), item("s@18", "Team standup", d(12, 18, 9, 30)),
        item("follow", "Dentist follow-up", d(1, 8, 10)),
    ]
    let reminders = [item("stamps", "Buy stamps"), item("milk", "Buy milk"), item("mom", "Call mom", d(12, 16, 18))]
    enum Want: Equatable { case one(String), choose([String]), none }
    let rows: [(String, [CalendarMatch.Item], Want)] = [
        ("the dentist appointment", events, .choose(["dentist", "follow"])),
        ("dentist follow up", events, .one("follow")),
        ("the dentist on friday", events, .one("dentist")),
        ("the 3 o'clock on friday", events, .one("dentist")),
        ("my 3 o'clock", events, .none),                       // nothing at 3 today
        ("the dentist on saturday", events, .choose(["dentist"])), // not on that day: ask, never act
        ("my standup", events, .one("s@17")),                  // a repeating event: its next occurrence
        ("lunch with sam", events, .one("lunch")),
        ("buy stamps", reminders, .one("stamps")),
        ("stamp", reminders, .one("stamps")),
        ("buy", reminders, .choose(["stamps", "milk"])),
        ("buy stamps", [reminders[1]], .choose(["milk"])),     // weak alone: ask
        ("the call mom reminder", reminders, .one("mom")),
        ("dinner", reminders, .none),
        ("", reminders, .none),
    ]
    for (spoken, items, want) in rows {
        let got = CalendarMatch.match(spoken, in: items, now: FixedClock.now, calendar: FixedClock.calendar,
                                      sameTitleOnce: items == events)
        let simple: Want = switch got {
        case .one(let c): .one(c.id)
        case .choose(let cs): .choose(cs.map(\.id))
        case .none: .none
        }
        #expect(simple == want, "\(spoken)")
    }
}
