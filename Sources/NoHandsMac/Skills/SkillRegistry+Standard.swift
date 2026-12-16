import NoHandsCore

extension SkillRegistry {
    /// The skills the app ships. A new skill adds one line here: its executor, in `Sources/NoHandsMac/Skills/`.
    public static var standard: SkillRegistry {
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
        ])
    }
}
