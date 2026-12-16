import Foundation

extension AppPack {
    /// Messages' own shortcuts and menu items (macOS 14.5 menu bar). There is no "send" phrase (`enter` sends) and no
    /// pin phrase (pin has no menu item or shortcut). "delete conversation" only opens Messages' own confirm.
    static let messages: AppPack = {
        func chord(_ key: Key, _ modifiers: Set<Modifier> = [.command]) -> [Action] { [.pressKey(KeyChord(key, modifiers))] }
        var confirms = Set<String>()
        // Phrases that wait for a spoken yes before they run.
        func asking(_ names: [String]) -> [String] { confirms.formUnion(names); return names }
        let groups: [([String], [Action])] = [
            (["new message", "new conversation", "new chat", "compose", "compose message", "start new message",
              "start a new message"], chord(.n)),
            (["next conversation", "next chat", "next message thread"], chord(.tab, [.control])),
            (["previous conversation", "previous chat", "last conversation"], chord(.tab, [.control, .shift])),
            (["search", "search messages", "search conversations", "find conversation"], chord(.f)),
            (["show details", "details", "conversation details", "show info", "info"], chord(.i)),
            (["mark as unread", "mark unread", "mark conversation as unread"], [.menuItem("Mark as Unread")]),
            (["mark as read", "mark read", "mark conversation as read"], [.menuItem("Mark as Read")]),
            (["emoji", "add emoji", "emoji picker", "show emoji"], [.menuItem("Emoji & Symbols")]),
            (["tapback", "add tapback", "react", "tapback message"], chord(.t)),
            (["close window", "close conversation window"], chord(.w)),
            (asking(["delete conversation", "delete this conversation", "delete the conversation"]),
             [.menuItem("Delete Conversation…")]),
        ]
        var phrases: [String: [Action]] = [:]
        for (names, actions) in groups { for name in names { phrases[name] = actions } }
        // App note (plan S8): which skill fits a request while Messages is in front.
        let note = "A text to a named person goes through messages.send, not by typing into the Messages window. " +
            "Words put in the message box with no person named are typed there. What someone wrote is messages.read_thread."
        return AppPack(name: "Messages", bundleIDs: ["com.apple.MobileSMS"], phrases: phrases, confirms: confirms, note: note)
    }()
}
