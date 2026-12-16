import NoHandsCore

extension SkillRegistry {
    /// The skills the app ships. A new skill adds one line here: its executor, in `Sources/NoHandsMac/Skills/`.
    public static var standard: SkillRegistry { standard(sinks: nil) }

    /// The same, writing into the bench's scratch containers when `sinks` is given (a `task-bench` run).
    public static func standard(sinks: SinkSettings?) -> SkillRegistry {
        SkillRegistry([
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
        ] + ActionSkill.all)
    }
}
