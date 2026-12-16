import Foundation

/// Longer forms of the one-syllable commands (P3). A one-syllable word ("tab", "save") is the easiest thing for the
/// recognizer to mishear ("Time.", "Say."), and a miss goes to the model instead of pressing the key. A longer form
/// carries more sound for the recognizer and for the near-miss pass. The short forms keep working; the HUD teaches the
/// surer form when a short one was probably misheard.
public enum ShortCommandForms {
    /// Phrases this adds to the global table, each with the short phrase whose actions it runs. Chosen on the speech
    /// benchmark (see docs/voice-commands.md); none is near another phrase, a pack phrase or a stop phrase (tested).
    public static let added: [String: String] = [
        "next field": "tab",    // tab 2 of 10 synthetic clips; "tab key" 3 to 4, "press tab" 3, "next field" 10
        "save file": "save",    // save 6 of 10; "save file" 10
    ]

    /// The form taught for each short phrase: an added one, or an older phrase that does the same and is heard better.
    public static let surer: [String: String] = [
        "tab": "next field", "save": "save file", "cut": "cut this", "up": "press up", "end": "press end",
        "home": "press home", "pause": "pause the music", "mute": "mute sound", "grid": "show grid", "click": "left click",
    ]

    /// The one-line hint after `phrase` ran from words heard as something else (a near miss, or the router's repair of
    /// a misheard command): which longer form to say next time. nil when the phrase has none, or was heard as said.
    public static func hint(heard: String, ranAs phrase: String) -> String? {
        let ran = CommandGrammar.normalize(phrase).joined(separator: " ")
        guard let form = surer[ran] else { return nil }
        let said = CommandGrammar.normalize(heard).joined(separator: " ")
        guard said != ran, said != form, !said.isEmpty else { return nil }
        return "say \"\(form)\" for a surer match"
    }
}
