import Foundation
import EventKit
import NoHandsCore

/// Why a calendar or reminders call did not go through, as the HUD line says it.
public enum EventStoreError: Error, Equatable, Sendable {
    case noCalendar(String)
    case noList(String)
    /// No default calendar or list for new items (none set up, or none writable).
    case noDefault
    /// The item changed or went away between the match and the write.
    case notFound
    case failed(String)

    public var line: String {
        switch self {
        case .noCalendar(let n): "no calendar called \(CalendarLines.title(n)): make it in Calendar"
        case .noList(let n): "no list called \(CalendarLines.title(n)) in Reminders"
        case .noDefault: "no calendar to add to: set a default in Calendar settings"
        case .notFound: "it changed meanwhile: say it again"
        case .failed: "couldn't save it: say it again"
        }
    }
}

/// The calendar and reminders calls the skills make, behind a protocol so the executors are tested with a fake. A nil
/// calendar or list means every one for a read and the user's default for a write; a name not found throws.
@MainActor public protocol EventStoring: AnyObject {
    /// Event occurrences that overlap `from` up to `to`, soonest first.
    func events(from: Date, to: Date, calendar: String?) throws(EventStoreError) -> [EventRecord]
    /// Open reminders (and done ones when `includeCompleted`).
    func reminders(list: String?, includeCompleted: Bool) async throws(EventStoreError) -> [ReminderRecord]
    func defaultCalendar() -> String?
    func defaultList() -> String?
    /// Adds an event and returns the name of the calendar it went to.
    func addEvent(title: String, slot: ItemSlot, location: String?, calendar: String?) throws(EventStoreError) -> String
    /// Moves this one occurrence (never the rest of a series).
    func moveEvent(_ event: EventRecord, to slot: ItemSlot) throws(EventStoreError)
    /// Adds a reminder and returns the name of the list it went to.
    func addReminder(title: String, due: ItemSlot?, list: String?) throws(EventStoreError) -> String
    func moveReminder(id: String, to due: ItemSlot) throws(EventStoreError)
    func completeReminder(id: String) throws(EventStoreError)
}

/// The real store through EventKit. It needs full access to events or reminders (`MacGrantChecker` asks the first time
/// a skill needs it). It writes only to the calendars and lists it is told, or the user's defaults, and never deletes.
@MainActor public final class MacEventStore: EventStoring {
    private var store: EKEventStore?
    private var madeWith: [Bool] = []

    public init() {}

    /// A store made before access was given reads nothing, so a change in access makes a fresh one.
    private func ek() -> EKEventStore {
        let access = [EKEventStore.authorizationStatus(for: .event) == .fullAccess,
                      EKEventStore.authorizationStatus(for: .reminder) == .fullAccess]
        if let store, access == madeWith { return store }
        let s = EKEventStore()
        store = s; madeWith = access
        return s
    }

    /// Names compare without case, and "shopping list" finds a list called "Shopping".
    nonisolated static func same(_ a: String, _ b: String) -> Bool {
        func key(_ s: String) -> String {
            var k = s.trimmingCharacters(in: .whitespaces).lowercased()
            if k.hasSuffix(" list") { k.removeLast(5) }
            if k.hasPrefix("my ") { k.removeFirst(3) }
            return k
        }
        return key(a) == key(b)
    }

    private func calendars(_ type: EKEntityType, named name: String?, writable: Bool) throws(EventStoreError) -> [EKCalendar]? {
        guard let name else { return nil }
        let found = ek().calendars(for: type).filter { Self.same($0.title, name) && (!writable || $0.allowsContentModifications) }
        if found.isEmpty { throw type == .event ? .noCalendar(name) : .noList(name) }
        return found
    }

    public func events(from: Date, to: Date, calendar: String?) throws(EventStoreError) -> [EventRecord] {
        let cals = try calendars(.event, named: calendar, writable: false)
        let s = ek()
        return s.events(matching: s.predicateForEvents(withStart: from, end: to, calendars: cals))
            .sorted { $0.startDate < $1.startDate }.map(Self.record)
    }

    static func record(_ e: EKEvent) -> EventRecord {
        let organizer = e.organizer
        return EventRecord(id: e.eventIdentifier ?? e.calendarItemIdentifier, title: e.title ?? "",
                           slot: ItemSlot(start: e.startDate, end: e.endDate, allDay: e.isAllDay), location: e.location,
                           calendar: e.calendar?.title ?? "", otherAttendees: e.attendees?.filter { !$0.isCurrentUser }.count ?? 0,
                           organizedByUser: organizer == nil || organizer?.isCurrentUser == true, modified: e.lastModifiedDate)
    }

    public func reminders(list: String?, includeCompleted: Bool) async throws(EventStoreError) -> [ReminderRecord] {
        let cals = try calendars(.reminder, named: list, writable: false)
        let s = ek()
        let predicate = includeCompleted ? s.predicateForReminders(in: cals)
            : s.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: cals)
        return await withCheckedContinuation { (done: CheckedContinuation<[ReminderRecord], Never>) in
            s.fetchReminders(matching: predicate, completion: Self.collect(done))
        }
    }

    /// EventKit calls back on a queue of its own: the reminders become plain records there, and only those cross.
    private nonisolated static func collect(_ done: CheckedContinuation<[ReminderRecord], Never>) -> @Sendable ([EKReminder]?) -> Void {
        { found in done.resume(returning: (found ?? []).map(record)) }
    }

    nonisolated static func record(_ r: EKReminder) -> ReminderRecord {
        var due: ItemSlot?
        if let c = r.dueDateComponents, let date = c.date ?? Calendar.current.date(from: c) {
            due = ItemSlot(start: date, end: nil, allDay: c.hour == nil)
        }
        return ReminderRecord(id: r.calendarItemIdentifier, title: r.title ?? "", due: due, list: r.calendar?.title ?? "",
                              completed: r.isCompleted, modified: r.lastModifiedDate)
    }

    public func defaultCalendar() -> String? { ek().defaultCalendarForNewEvents?.title }
    public func defaultList() -> String? { ek().defaultCalendarForNewReminders()?.title }

    public func addEvent(title: String, slot: ItemSlot, location: String?, calendar: String?) throws(EventStoreError) -> String {
        let s = ek()
        guard let cal = try calendars(.event, named: calendar, writable: true)?.first ?? s.defaultCalendarForNewEvents else {
            throw .noDefault
        }
        let e = EKEvent(eventStore: s)
        e.title = title; e.location = location; e.calendar = cal
        apply(slot, to: e)
        do { try s.save(e, span: .thisEvent, commit: true) } catch { throw .failed(error.localizedDescription) }
        return cal.title
    }

    /// An all-day item ends a second before the next day, as Calendar itself saves one.
    private func apply(_ slot: ItemSlot, to e: EKEvent) {
        e.isAllDay = slot.allDay
        e.startDate = slot.start
        let end = slot.end ?? slot.start.addingTimeInterval(SpokenTime.defaultLength)
        e.endDate = slot.allDay ? max(slot.start, end.addingTimeInterval(-1)) : end
    }

    public func moveEvent(_ event: EventRecord, to slot: ItemSlot) throws(EventStoreError) {
        let s = ek()
        let cals = try calendars(.event, named: event.calendar, writable: true)
        let around = s.predicateForEvents(withStart: event.slot.start.addingTimeInterval(-1),
                                          end: (event.slot.end ?? event.slot.start).addingTimeInterval(1), calendars: cals)
        guard let e = s.events(matching: around).first(where: {
            ($0.eventIdentifier ?? $0.calendarItemIdentifier) == event.id && $0.startDate == event.slot.start
        }) else { throw .notFound }
        apply(slot, to: e)
        do { try s.save(e, span: .thisEvent, commit: true) } catch { throw .failed(error.localizedDescription) }
    }

    public func addReminder(title: String, due: ItemSlot?, list: String?) throws(EventStoreError) -> String {
        let s = ek()
        guard let cal = try calendars(.reminder, named: list, writable: true)?.first ?? s.defaultCalendarForNewReminders() else {
            throw .noDefault
        }
        let r = EKReminder(eventStore: s)
        r.title = title; r.calendar = cal
        if let due { r.dueDateComponents = Self.components(due) }
        do { try s.save(r, commit: true) } catch { throw .failed(error.localizedDescription) }
        return cal.title
    }

    static func components(_ due: ItemSlot) -> DateComponents {
        var c = Calendar.current.dateComponents(due.allDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute],
                                                from: due.start)
        c.calendar = Calendar.current; c.timeZone = due.allDay ? nil : Calendar.current.timeZone
        return c
    }

    private func reminder(_ id: String) throws(EventStoreError) -> EKReminder {
        guard let r = ek().calendarItem(withIdentifier: id) as? EKReminder else { throw .notFound }
        return r
    }

    public func moveReminder(id: String, to due: ItemSlot) throws(EventStoreError) {
        let r = try reminder(id)
        r.dueDateComponents = Self.components(due)
        do { try ek().save(r, commit: true) } catch { throw .failed(error.localizedDescription) }
    }

    public func completeReminder(id: String) throws(EventStoreError) {
        let r = try reminder(id)
        r.isCompleted = true
        do { try ek().save(r, commit: true) } catch { throw .failed(error.localizedDescription) }
    }
}

/// The task bench's `read:calendar` and `read:reminders` sink reader: what changed in the scratch calendar or list since
/// the run began (added, moved or checked off). Nil when it can't be read (no access, no scratch calendar or list).
public struct EventSinkReader: SinkReading {
    public init() {}

    public func items(in sink: ScenarioSink, settings: SinkSettings, since: Date) async -> [SinkItem]? {
        await Self.read(sink, settings: settings, since: since)
    }

    @MainActor static func read(_ sink: ScenarioSink, settings: SinkSettings, since: Date, store: any EventStoring = MacEventStore(),
                                calendar: Calendar = .current) async -> [SinkItem]? {
        func fresh(_ d: Date?) -> Bool { (d ?? .distantPast) >= since }
        switch sink {
        case .calendar:
            let day: TimeInterval = 86_400
            guard let events = try? store.events(from: since.addingTimeInterval(-30 * day), to: since.addingTimeInterval(365 * day),
                                                 calendar: settings.scratchCalendar) else { return nil }
            return events.filter { fresh($0.modified) }.sorted { ($0.modified ?? since) < ($1.modified ?? since) }.map {
                SinkItem(container: $0.calendar, title: $0.title, text: CalendarLines.event($0, now: since, calendar: calendar))
            }
        case .reminders:
            guard let all = try? await store.reminders(list: settings.scratchList, includeCompleted: true) else { return nil }
            return all.filter { fresh($0.modified) }.sorted { ($0.modified ?? since) < ($1.modified ?? since) }.map {
                SinkItem(container: $0.list, title: $0.title,
                         text: CalendarLines.reminder($0, now: since, calendar: calendar, showList: false) + ($0.completed ? ", done" : ""))
            }
        default: return nil
        }
    }
}
