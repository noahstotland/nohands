import Foundation
import NoHandsCore

/// What the seven calendar and reminder executors share (plan S5): one store, where they read and write
/// (`EventTargets`: the user's defaults in the app, the scratch calendar and list in a bench run), and the clock.
@MainActor public struct EventSkillContext {
    let store: any EventStoring
    let targets: EventTargets
    let now: @Sendable () -> Date
    let calendar: Calendar

    public init(store: any EventStoring, targets: EventTargets = .user, now: @escaping @Sendable () -> Date = { Date() },
                calendar: Calendar = .current) {
        self.store = store; self.targets = targets; self.now = now; self.calendar = calendar
    }

    /// How far ahead a spoken event is looked for ("move the dentist").
    static let horizon: TimeInterval = 60 * 86_400
    static let listLimit = 25

    public static let noEventLine = "no upcoming event matches that"
    public static let noReminderLine = "no open reminder matches that"
    public static let missingWhenLine = "say when: a day and a time"
    public static func chooseLine(_ n: Int, _ kind: String) -> String { "\(n) \(kind) match: say which" }

    func parse(_ words: String?) -> SpokenTime?? {
        guard let w = words?.trimmingCharacters(in: .whitespacesAndNewlines), !w.isEmpty else { return .some(nil) }
        guard let t = SpokenTime.parse(w, now: now(), calendar: calendar) else { return nil }
        return .some(t)
    }

    /// The upcoming events the words name: one, a choice, or a failure line.
    func findEvent(_ words: String) -> Result<EventRecord, SkillResultBox> {
        let t = now()
        let events: [EventRecord]
        do { events = try store.events(from: t, to: t.addingTimeInterval(Self.horizon), calendar: targets.calendar) }
        catch { return .failure(SkillResultBox(.failed(error.line))) }
        let items = events.enumerated().map { i, e in
            CalendarMatch.Item(id: String(i), title: e.title, start: e.slot.start, label: CalendarLines.event(e, now: t, calendar: calendar))
        }
        switch CalendarMatch.match(words, in: items, now: t, calendar: calendar, sameTitleOnce: true) {
        case .one(let c): return Int(c.id).map { .success(events[$0]) } ?? .failure(SkillResultBox(.failed(Self.noEventLine)))
        case .choose(let cs): return .failure(SkillResultBox(.needsChoice(Self.chooseLine(cs.count, "events"), options: cs)))
        case .none: return .failure(SkillResultBox(.failed(Self.noEventLine)))
        }
    }

    /// The open reminder the words name, in the target list (every list in the app).
    func findReminder(_ words: String) async -> Result<ReminderRecord, SkillResultBox> {
        let open: [ReminderRecord]
        do { open = try await store.reminders(list: targets.list, includeCompleted: false) }
        catch { return .failure(SkillResultBox(.failed(error.line))) }
        let t = now()
        let sorted = open.sorted { ($0.due?.start ?? .distantFuture) < ($1.due?.start ?? .distantFuture) }
        let items = sorted.enumerated().map { i, r in
            CalendarMatch.Item(id: String(i), title: r.title, start: r.due?.start,
                               label: CalendarLines.reminder(r, now: t, calendar: calendar, showList: targets.list == nil))
        }
        switch CalendarMatch.match(words, in: items, now: t, calendar: calendar) {
        case .one(let c): return Int(c.id).map { .success(sorted[$0]) } ?? .failure(SkillResultBox(.failed(Self.noReminderLine)))
        case .choose(let cs): return .failure(SkillResultBox(.needsChoice(Self.chooseLine(cs.count, "reminders"), options: cs)))
        case .none: return .failure(SkillResultBox(.failed(Self.noReminderLine)))
        }
    }

    /// A due date from spoken words: a time, or a whole day.
    static func due(_ t: SpokenTime, calendar: Calendar) -> ItemSlot? {
        t.newSlot(calendar: calendar).map { ItemSlot(start: $0.start, end: nil, allDay: $0.allDay) }
    }
}

/// A `SkillResult` as a `Result` failure.
public struct SkillResultBox: Error { public let result: SkillResult; init(_ r: SkillResult) { result = r } }

/// `calendar.list(when)`, class `reads_private`: the events in the window said (today when nothing is), as short lines
/// (title, day, time, place) for an answer step.
@MainActor public struct CalendarList: SkillExecuting {
    public let skill = "calendar.list"
    public let grants: [SkillGrant] = [.calendars]
    let context: EventSkillContext
    public init(_ context: EventSkillContext) { self.context = context }

    public static let noneLine = "nothing on your calendar then"
    public static func foundLine(_ n: Int) -> String { n == 1 ? "1 event" : "\(n) events" }

    public func effect(of call: SkillCall) -> SkillEffect? { SkillEffect(skill: skill, container: context.targets.calendar) }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        guard let parsed = context.parse(cleared.call.text("when")) else { return .failed(SpokenTime.notATimeLine) }
        let c = context.calendar, now = context.now()
        let today = c.startOfDay(for: now)
        let window = parsed.map { ($0.start, $0.end) } ?? (today, c.date(byAdding: .day, value: 1, to: today) ?? today)
        let events: [EventRecord]
        do { events = try context.store.events(from: window.0, to: window.1, calendar: context.targets.calendar) }
        catch { return .failed(error.line) }
        let lines = events.prefix(EventSkillContext.listLimit).map { CalendarLines.event($0, now: now, calendar: c) }
        return .value(.list(Array(lines)), line: lines.isEmpty ? Self.noneLine : Self.foundLine(events.count))
    }
}

/// `calendar.create(title, when, location)`, class `none`: a new event in the target calendar (the user's default in the
/// app). A day alone makes an all-day event; a start alone lasts `SpokenTime.defaultLength`. No invitees.
@MainActor public struct CalendarCreate: SkillExecuting {
    public let skill = "calendar.create"
    public let grants: [SkillGrant] = [.calendars]
    let context: EventSkillContext
    public init(_ context: EventSkillContext) { self.context = context }

    public func effect(of call: SkillCall) -> SkillEffect? {
        SkillEffect(skill: skill, container: context.targets.calendar ?? context.store.defaultCalendar())
    }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let title = CalendarLines.title(cleared.call.text("title") ?? "")
        guard let parsed = context.parse(cleared.call.text("when")) else { return .failed(SpokenTime.notATimeLine) }
        guard let when = parsed else { return .failed(EventSkillContext.missingWhenLine) }
        guard let slot = when.newSlot(calendar: context.calendar) else { return .failed(SpokenTime.notATimeLine) }
        let location = cleared.call.text("location").map(CalendarLines.title)
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        do {
            let cal = try context.store.addEvent(title: title, slot: slot, location: location, calendar: context.targets.calendar)
            let e = EventRecord(id: "", title: title, slot: slot, location: location, calendar: cal)
            return .done("added \(CalendarLines.event(e, now: context.now(), calendar: context.calendar))")
        } catch { return .failed(error.line) }
    }
}

/// `calendar.move(event, to)`, class `sends`: moves one upcoming occurrence. Other attendees get an update from the
/// calendar server, so the yes line and the done line say so. Someone else's meeting with attendees is not moved.
@MainActor public struct CalendarMove: SkillExecuting {
    public let skill = "calendar.move"
    public let grants: [SkillGrant] = [.calendars]
    let context: EventSkillContext
    public init(_ context: EventSkillContext) { self.context = context }

    public static func notOrganizerLine(_ title: String) -> String { "someone else organized \(CalendarLines.title(title)): ask them to move it" }
    static func invitees(_ n: Int) -> String { n == 1 ? "its 1 invitee" : "its \(n) invitees" }

    /// The event and where it goes, or the result that stops it.
    func plan(_ call: SkillCall) -> Result<(EventRecord, ItemSlot), SkillResultBox> {
        let found = context.findEvent(call.text("event") ?? "")
        guard case .success(let event) = found else { return found.map { ($0, $0.slot) } }
        if !event.organizedByUser, event.otherAttendees > 0 { return .failure(SkillResultBox(.failed(Self.notOrganizerLine(event.title)))) }
        guard case .some(.some(let to)) = context.parse(call.text("to")), let slot = to.moving(event.slot, calendar: context.calendar)
        else { return .failure(SkillResultBox(.failed(SpokenTime.notATimeLine))) }
        return .success((event, slot))
    }

    func describe(_ event: EventRecord, _ slot: ItemSlot) -> String {
        "\(CalendarLines.title(event.title)) to \(CalendarLines.when(slot, now: context.now(), calendar: context.calendar))"
    }

    public func confirmation(of call: SkillCall) -> String? {
        guard case .success(let (event, slot)) = plan(call) else { return nil }
        return "move \(describe(event, slot))" + (event.otherAttendees > 0 ? " and update \(Self.invitees(event.otherAttendees))" : "")
    }

    public func effect(of call: SkillCall) -> SkillEffect? {
        if let c = context.targets.calendar { return SkillEffect(skill: skill, container: c) }
        guard case .success(let (event, _)) = plan(call) else { return SkillEffect(skill: skill) }
        return SkillEffect(skill: skill, container: event.calendar)
    }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let (event, slot): (EventRecord, ItemSlot)
        switch plan(cleared.call) {
        case .failure(let box): return box.result
        case .success(let p): (event, slot) = p
        }
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        do { try context.store.moveEvent(event, to: slot) } catch { return .failed(error.line) }
        let told = event.otherAttendees > 0 ? "; \(Self.invitees(event.otherAttendees)) get an update" : ""
        return .done("moved \(describe(event, slot))\(told)")
    }
}

/// `reminders.list(when, list)`, class `reads_private`: open reminders, in the named list or every list, due in the
/// window when one is said, soonest first and undated last.
@MainActor public struct RemindersList: SkillExecuting {
    public let skill = "reminders.list"
    public let grants: [SkillGrant] = [.reminders]
    let context: EventSkillContext
    public init(_ context: EventSkillContext) { self.context = context }

    public static let noneLine = "no open reminders then"
    public static func foundLine(_ n: Int) -> String { n == 1 ? "1 reminder" : "\(n) reminders" }

    func list(_ call: SkillCall) -> String? { call.text("list").flatMap { $0.isEmpty ? nil : $0 } ?? context.targets.list }

    public func effect(of call: SkillCall) -> SkillEffect? { SkillEffect(skill: skill, container: list(call)) }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        guard let parsed = context.parse(cleared.call.text("when")) else { return .failed(SpokenTime.notATimeLine) }
        let scope = list(cleared.call)
        var open: [ReminderRecord]
        do { open = try await context.store.reminders(list: scope, includeCompleted: false) } catch { return .failed(error.line) }
        if let w = parsed { open = open.filter { r in r.due.map { $0.start >= w.start && $0.start < w.end } ?? false } }
        open.sort { ($0.due?.start ?? .distantFuture) < ($1.due?.start ?? .distantFuture) }
        let now = context.now()
        let lines = open.prefix(EventSkillContext.listLimit).map {
            CalendarLines.reminder($0, now: now, calendar: context.calendar, showList: scope == nil)
        }
        return .value(.list(Array(lines)), line: lines.isEmpty ? Self.noneLine : Self.foundLine(open.count))
    }
}

/// `reminders.create(title, when, list)`, class `none`: a new reminder in the named list, else the target list (the
/// user's default in the app); due at the time or on the day said, undated when nothing is.
@MainActor public struct RemindersCreate: SkillExecuting {
    public let skill = "reminders.create"
    public let grants: [SkillGrant] = [.reminders]
    let context: EventSkillContext
    public init(_ context: EventSkillContext) { self.context = context }

    func list(_ call: SkillCall) -> String? { call.text("list").flatMap { $0.isEmpty ? nil : $0 } ?? context.targets.list }

    public func effect(of call: SkillCall) -> SkillEffect? {
        SkillEffect(skill: skill, container: list(call) ?? context.store.defaultList())
    }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let title = CalendarLines.title(cleared.call.text("title") ?? "")
        guard let parsed = context.parse(cleared.call.text("when")) else { return .failed(SpokenTime.notATimeLine) }
        var due: ItemSlot?
        if let w = parsed {
            guard let d = EventSkillContext.due(w, calendar: context.calendar) else { return .failed(SpokenTime.notATimeLine) }
            due = d
        }
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        do {
            let listName = try context.store.addReminder(title: title, due: due, list: list(cleared.call))
            let r = ReminderRecord(id: "", title: title, due: due, list: listName)
            return .done("added \(CalendarLines.reminder(r, now: context.now(), calendar: context.calendar, showList: true))")
        } catch { return .failed(error.line) }
    }
}

/// `reminders.move(reminder, to)`, class `none`: a new due date for one open reminder. A day alone keeps the time.
@MainActor public struct RemindersMove: SkillExecuting {
    public let skill = "reminders.move"
    public let grants: [SkillGrant] = [.reminders]
    let context: EventSkillContext
    public init(_ context: EventSkillContext) { self.context = context }

    public func effect(of call: SkillCall) -> SkillEffect? { SkillEffect(skill: skill, container: context.targets.list) }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        guard case .some(.some(let to)) = context.parse(cleared.call.text("to")) else { return .failed(SpokenTime.notATimeLine) }
        let reminder: ReminderRecord
        switch await context.findReminder(cleared.call.text("reminder") ?? "") {
        case .failure(let box): return box.result
        case .success(let r): reminder = r
        }
        let moved = reminder.due.flatMap { to.moving($0, calendar: context.calendar) } ?? EventSkillContext.due(to, calendar: context.calendar)
        guard let due = moved else { return .failed(SpokenTime.notATimeLine) }
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        do { try context.store.moveReminder(id: reminder.id, to: due) } catch { return .failed(error.line) }
        return .done("\(CalendarLines.title(reminder.title)) now due \(CalendarLines.when(due, now: context.now(), calendar: context.calendar))")
    }
}

/// `reminders.complete(reminder)`, class `none`: checks off one open reminder. It deletes nothing.
@MainActor public struct RemindersComplete: SkillExecuting {
    public let skill = "reminders.complete"
    public let grants: [SkillGrant] = [.reminders]
    let context: EventSkillContext
    public init(_ context: EventSkillContext) { self.context = context }

    public func effect(of call: SkillCall) -> SkillEffect? { SkillEffect(skill: skill, container: context.targets.list) }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let reminder: ReminderRecord
        switch await context.findReminder(cleared.call.text("reminder") ?? "") {
        case .failure(let box): return box.result
        case .success(let r): reminder = r
        }
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        do { try context.store.completeReminder(id: reminder.id) } catch { return .failed(error.line) }
        return .done("checked off \(CalendarLines.title(reminder.title))")
    }
}
