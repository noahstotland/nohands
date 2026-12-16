import NoHandsCore

extension SkillRegistry {
    /// The skills the app ships. A new skill adds one line here: its executor, in `Sources/NoHandsMac/Skills/`.
    public static var standard: SkillRegistry { make(scratch: nil) }

    /// The same for a `task-bench` run: calendar, reminder and note skills read and write only the scratch containers.
    /// With no sink settings they are the default scratch names (`SinkSettings.defaultScratch`), never the user's own.
    public static func bench(sinks: SinkSettings?) -> SkillRegistry { make(scratch: sinks ?? SinkSettings(ownAddress: "")) }

    private static func make(scratch sinks: SinkSettings?) -> SkillRegistry {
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
            FilesFind(),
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
