import Testing
import Foundation
import NoHandsCore
@testable import NoHandsMac

/// Calendar and reminders in memory: records every write.
@MainActor private final class FakeEventStore: EventStoring {
    var events: [EventRecord]
    var reminders: [ReminderRecord]
    var calendars = ["Home", "NoHands Bench"]
    var writes: [String] = []

    init(events: [EventRecord] = [], reminders: [ReminderRecord] = []) { self.events = events; self.reminders = reminders }

    func check(_ name: String?, list: Bool) throws(EventStoreError) {
        guard let name, !calendars.contains(where: { MacEventStore.same($0, name) }) else { return }
        throw list ? .noList(name) : .noCalendar(name)
    }
    func events(from: Date, to: Date, calendar: String?) throws(EventStoreError) -> [EventRecord] {
        try check(calendar, list: false)
        return events.filter { $0.slot.start < to && ($0.slot.end ?? $0.slot.start) > from && (calendar == nil || $0.calendar == calendar) }
    }
    func reminders(list: String?, includeCompleted: Bool) async throws(EventStoreError) -> [ReminderRecord] {
        try check(list, list: true)
        return reminders.filter { (includeCompleted || !$0.completed) && (list == nil || $0.list == list) }
    }
    func defaultCalendar() -> String? { "Home" }
    func defaultList() -> String? { "Reminders" }
    func addEvent(title: String, slot: ItemSlot, location: String?, calendar: String?) throws(EventStoreError) -> String {
        try check(calendar, list: false)
        writes.append("add \(title) \(slot.start.timeIntervalSince(SkillClock.now)) allDay=\(slot.allDay) in \(calendar ?? "Home")")
        return calendar ?? "Home"
    }
    func moveEvent(_ event: EventRecord, to slot: ItemSlot) throws(EventStoreError) {
        writes.append("move \(event.title) \(slot.start.timeIntervalSince(event.slot.start))")
    }
    func addReminder(title: String, due: ItemSlot?, list: String?) throws(EventStoreError) -> String {
        try check(list, list: true)
        writes.append("remind \(title) due=\(due.map { "\($0.start.timeIntervalSince(SkillClock.now))" } ?? "none") in \(list ?? "Reminders")")
        return list ?? "Reminders"
    }
    func moveReminder(id: String, to due: ItemSlot) throws(EventStoreError) { writes.append("due \(id) \(due.start.timeIntervalSince(SkillClock.now))") }
    func completeReminder(id: String) throws(EventStoreError) { writes.append("done \(id)") }
}

/// Wednesday 16 December 2026, 10:30 in New York.
private enum SkillClock {
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        c.locale = Locale(identifier: "en_US")
        return c
    }()
    static func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }
    static let now = at(16, 10, 30)
}

private func skill(_ name: String, _ fields: [String: String]) -> SkillCall {
    try! SkillCall.decode(["skill": name, "fields": fields], catalog: SkillCatalog.all)
}

@MainActor private func registry(_ store: FakeEventStore, _ targets: EventTargets = .user) -> SkillRegistry {
    let c = EventSkillContext(store: store, targets: targets, now: { SkillClock.now }, calendar: SkillClock.calendar)
    return SkillRegistry([CalendarList(c), CalendarCreate(c), CalendarMove(c), RemindersList(c), RemindersCreate(c),
                          RemindersMove(c), RemindersComplete(c)])
}

/// Each skill through `SkillRunner`: what it writes, what it says, and what it refuses rather than guess.
@MainActor @Test func calendarAndReminderSkillsActAskOrRefuse() async {
    let dentist = EventRecord(id: "d", title: "Dentist", slot: ItemSlot(start: SkillClock.at(18, 15), end: SkillClock.at(18, 16), allDay: false),
                              location: "12 Main St", calendar: "Home")
    let review = EventRecord(id: "r", title: "Design review", slot: ItemSlot(start: SkillClock.at(17, 11), end: SkillClock.at(17, 12), allDay: false),
                             calendar: "Home", otherAttendees: 2)
    let theirs = EventRecord(id: "t", title: "Board meeting", slot: ItemSlot(start: SkillClock.at(17, 14), end: SkillClock.at(17, 15), allDay: false),
                             calendar: "Home", otherAttendees: 5, organizedByUser: false)
    let stamps = ReminderRecord(id: "s", title: "Buy stamps", due: ItemSlot(start: SkillClock.at(17, 9), end: nil, allDay: false))
    let milk = ReminderRecord(id: "m", title: "Buy milk")
    let hour: TimeInterval = 3600

    // (call, the line, or nil to skip; the writes; the yes questions asked)
    let rows: [(SkillCall, String?, [String], [String])] = [
        (skill("calendar.create", ["title": "Lunch", "when": "friday at 1"]), nil, ["add Lunch \(2 * 24 * hour + 2.5 * hour) allDay=false in Home"], []),
        (skill("calendar.create", ["title": "Holiday", "when": "friday"]), nil, ["add Holiday \(2 * 24 * hour - 10.5 * hour) allDay=true in Home"], []),
        (skill("calendar.create", ["title": "Lunch", "when": "banana"]), SpokenTime.notATimeLine, [], []),
        (skill("calendar.create", ["title": "Lunch", "when": "next week"]), SpokenTime.notATimeLine, [], []),
        (skill("calendar.create", ["title": "Lunch"]), EventSkillContext.missingWhenLine, [], []),
        (skill("calendar.move", ["event": "the dentist appointment", "to": "4pm friday"]), "moved Dentist to Fri, Dec 18 4:00 PM", ["move Dentist \(hour)"],
         ["yes? move Dentist to Fri, Dec 18 4:00 PM"]),
        (skill("calendar.move", ["event": "design review", "to": "friday"]), "moved Design review to Fri, Dec 18 11:00 AM; its 2 invitees get an update",
         ["move Design review \(24 * hour)"], ["yes? move Design review to Fri, Dec 18 11:00 AM and update its 2 invitees"]),
        (skill("calendar.move", ["event": "board meeting", "to": "friday"]), CalendarMove.notOrganizerLine("Board meeting"), [],
         ["yes? move an existing event to a new time"]),
        (skill("calendar.move", ["event": "yoga", "to": "friday"]), EventSkillContext.noEventLine, [], ["yes? move an existing event to a new time"]),
        (skill("reminders.create", ["title": "Call mom", "when": "tonight"]), nil, ["remind Call mom due=\(9.5 * hour) in Reminders"], []),
        (skill("reminders.create", ["title": "Eggs", "list": "groceries"]), EventStoreError.noList("groceries").line, [], []),
        (skill("reminders.complete", ["reminder": "buy stamps"]), "checked off Buy stamps", ["done s"], []),
        (skill("reminders.complete", ["reminder": "buy"]), EventSkillContext.chooseLine(2, "reminders"), [], []),
        (skill("reminders.complete", ["reminder": "walk the dog"]), EventSkillContext.noReminderLine, [], []),
        (skill("reminders.move", ["reminder": "stamps", "to": "friday"]), "Buy stamps now due Fri, Dec 18 9:00 AM", ["due s \(2 * 24 * hour - 1.5 * hour)"], []),
        (skill("reminders.move", ["reminder": "stamps", "to": "someday"]), SpokenTime.notATimeLine, [], []),
    ]
    for (call, line, writes, asked) in rows {
        let store = FakeEventStore(events: [review, theirs, dentist], reminders: [stamps, milk])
        let consent = FakeConsent()
        let result = await SkillRunner(registry: registry(store), grants: FakeGrants()).run(call, consent: consent)
        if let line { #expect(result.line == line, "\(call.name) \(call.fields)") }
        #expect(store.writes == writes, "\(call.name) \(call.fields)")
        #expect(consent.asked == asked, "\(call.name) \(call.fields)")
    }

    // Lists: short lines, soonest first; nothing; a missing grant names what to allow.
    let store = FakeEventStore(events: [review, dentist], reminders: [stamps, milk])
    let runner = SkillRunner(registry: registry(store), grants: FakeGrants([.reminders: .denied]))
    #expect(await runner.run(skill("calendar.list", ["when": "this week"]), consent: nil)
        == .value(.list(["Design review, tomorrow 11:00 AM", "Dentist, Fri, Dec 18 3:00 PM, 12 Main St"]), line: CalendarList.foundLine(2)))
    #expect(await runner.run(skill("calendar.list", ["when": "next week"]), consent: nil) == .value(.list([]), line: CalendarList.noneLine))
    #expect(await runner.run(skill("reminders.list", [:]), consent: nil) == .failed(AutomationAccess.missingLine(.reminders, status: .denied)!))
}

/// Where each call reads or writes, for the bench gate: the scratch calendar and list in a bench run, the user's own
/// otherwise; a list the user names is reported as said, so the gate refuses it unless it is the scratch.
@MainActor @Test func calendarSkillsReportTheirContainer() {
    let bench = EventTargets.bench(SinkSettings(ownAddress: "me@example.com"))
    let rows: [(EventTargets, SkillCall, String?)] = [
        (bench, skill("calendar.list", [:]), "NoHands Bench"),
        (bench, skill("calendar.create", ["title": "Lunch", "when": "friday"]), "NoHands Bench"),
        (bench, skill("calendar.move", ["event": "lunch", "to": "friday"]), "NoHands Bench"),
        (bench, skill("reminders.list", [:]), "NoHands Bench"),
        (bench, skill("reminders.create", ["title": "Eggs"]), "NoHands Bench"),
        (bench, skill("reminders.create", ["title": "Eggs", "list": "Groceries"]), "Groceries"),
        (bench, skill("reminders.move", ["reminder": "eggs", "to": "friday"]), "NoHands Bench"),
        (bench, skill("reminders.complete", ["reminder": "eggs"]), "NoHands Bench"),
        (.user, skill("calendar.create", ["title": "Lunch", "when": "friday"]), "Home"),
        (.user, skill("reminders.create", ["title": "Eggs"]), "Reminders"),
        (.user, skill("calendar.list", [:]), nil),
    ]
    for (targets, call, want) in rows {
        let effect = registry(FakeEventStore(), targets).executor(for: call.name)?.effect(of: call)
        #expect(effect != nil && effect?.container == want, "\(call.name) \(call.fields)")
    }
}
