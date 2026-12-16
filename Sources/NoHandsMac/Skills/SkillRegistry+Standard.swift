import NoHandsCore

extension SkillRegistry {
    /// The skills the app ships. A new skill adds one line here: its executor, in `Sources/NoHandsMac/Skills/`.
    public static var standard: SkillRegistry { standard(sinks: nil) }

    /// The same, writing into the bench's scratch containers when `sinks` is given (a `task-bench` run).
    public static func standard(sinks: SinkSettings?) -> SkillRegistry {
        // Calendar and reminder skills read and write only the scratch calendar and list in a bench run.
        let events = EventSkillContext(store: MacEventStore(), targets: sinks.map { EventTargets.bench($0) } ?? .user)
        return SkillRegistry([
            MessagesSend(),
            MessagesOpenThread(),
            ContactsFind(),
            MessagesReadThread(),
            MailReadMessage(),
            MailSearch(),
            MailDraft(),
            MailDraftReply(),
            MailSendDraft(),
            NotesCreate(folder: sinks?.scratchNotesFolder),
            CalendarList(events),
            CalendarCreate(events),
            CalendarMove(events),
            RemindersList(events),
            RemindersCreate(events),
            RemindersMove(events),
            RemindersComplete(events),
            ShortcutsRun(),
        ] + ActionSkill.all)
    }
}
