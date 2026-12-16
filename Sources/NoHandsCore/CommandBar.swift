import Foundation

// The command bar (plan U1): a request typed on a registered hotkey, run by the same pipeline as speech. Pure: the
// hotkey's parsing, the bar's state, and the rules that make typed text differ from speech where it should.

/// Where a request came from. Typed text joins the pipeline where a final transcript does; these are the only places
/// the two differ, each on purpose.
public enum EntrySource: String, Sendable, Equatable {
    case speech, typed

    /// A near miss of a stop phrase ("aboard" for "abort") stops a running task only when it was heard: the recognizer
    /// slips, the keyboard does not. Typed "stop" is exact.
    public var stopsOnNearMiss: Bool { self == .speech }
    /// The speaker check (voice print) and the own-voice echo check apply to sound only.
    public var speakerCheck: Bool { self == .speech }
    /// Dictation mode types what it hears; a typed request is a request in every mode (`ModeMachine.routeTyped`).
    public var dictationTypesIt: Bool { self == .speech }
    /// The corrections log and the speech bench measure the recognizer: typed text is not speech to them.
    public var countsAsSpeech: Bool { self == .speech }
    /// Recognizer alternatives and low-confidence words: typed text has none.
    public var hasUncertainWords: Bool { self == .speech }

    /// A stop phrase from this source. `busy`: a task runs or NoHands speaks (near misses count for speech only).
    public func isStop(_ text: String, attention: AttentionGate, busy: Bool) -> Bool {
        attention.isStop(text, busy: busy && stopsOnNearMiss)
    }
}

/// What typed text enters the pipeline as.
public enum TypedEntry {
    /// The longest request the bar takes, in characters (a skill's text field holds 2000).
    public static let maxLength = 2000

    /// `typed` as the pipeline should see it: one line, trimmed, at most `maxLength` characters; nil when nothing is
    /// left. With an attention word set, typed text needs none: the word is put in front when the user did not type it,
    /// so every check that asks "was NoHands addressed" (routing, the draft card, a confirm, a model's question) treats
    /// it as a spoken request that used the word.
    public static func asHeard(_ typed: String, attention: AttentionGate) -> String? {
        let line = typed.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !CommandGrammar.normalize(line).isEmpty else { return nil }
        let text = String(line.prefix(maxLength))
        switch attention.check(text) {
        case .off, .addressed: return text
        case .wordOnly: return nil
        case .notAddressed: return attention.words.joined(separator: " ") + ", " + text
        }
    }
}

/// The bar's own state: open or closed, what is in the field, and the requests sent from it this session (kept in
/// memory only, never written to disk). The up arrow walks back through them, the down arrow forward.
public struct CommandBarState: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case closed, open
        /// Return was pressed: the bar is gone and waits for the app that was in front to have focus again.
        case submitting(String)
    }

    /// What Escape does.
    public enum EscapeAction: Sendable, Equatable {
        case close
        /// Something runs (a task, the draft card, a question): Escape is a stop key for it, then the bar closes.
        case stopAndClose
    }

    public static let historyLimit = 20

    public private(set) var phase: Phase = .closed
    public var text = ""
    /// Oldest first.
    public private(set) var history: [String] = []
    /// The history entry the field shows while walking it; nil when it shows the user's own words.
    private var recall: Int?
    /// What the field held before the up arrow, given back by walking past the newest entry.
    private var draft = ""

    public init(history: [String] = []) { self.history = Array(history.suffix(Self.historyLimit)) }

    public var isOpen: Bool { phase == .open }

    /// The hotkey or the menu item: opens a closed bar empty, closes an open one. Ignored while a request is handed
    /// over. True when the bar is open afterwards.
    @discardableResult
    public mutating func toggle() -> Bool {
        switch phase {
        case .closed: open()
        case .open: close()
        case .submitting: break
        }
        return isOpen
    }

    public mutating func open() {
        guard phase == .closed else { return }
        phase = .open
        text = ""
        recall = nil
        draft = ""
    }

    public mutating func close() {
        phase = .closed
        text = ""
        recall = nil
    }

    /// Return: what to run, or nil for an empty field (the bar stays open). The request goes in the history (a repeat
    /// of the newest entry is not added twice) and the bar waits for focus to return.
    public mutating func submit() -> String? {
        guard phase == .open else { return nil }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        if history.last != line { history.append(line) }
        if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
        phase = .submitting(line)
        text = ""
        recall = nil
        return line
    }

    /// The app that was in front has focus again: the request may run now. Closes the bar.
    public mutating func focusReturned() -> String? {
        guard case .submitting(let line) = phase else { return nil }
        phase = .closed
        return line
    }

    public mutating func escape(running: Bool) -> EscapeAction {
        close()
        return running ? .stopAndClose : .close
    }

    /// The up arrow: the next older request, if there is one.
    public mutating func up() {
        guard phase == .open, !history.isEmpty else { return }
        if let recall {
            guard recall > 0 else { return }
            self.recall = recall - 1
        } else {
            draft = text
            recall = history.count - 1
        }
        text = history[self.recall!]
    }

    /// The down arrow: the next newer request, then back to what the user was typing.
    public mutating func down() {
        guard phase == .open, let recall else { return }
        if recall + 1 < history.count {
            self.recall = recall + 1
            text = history[recall + 1]
        } else {
            self.recall = nil
            text = draft
        }
    }
}

/// A registered hotkey: one key with modifiers, as Carbon's `RegisterEventHotKey` takes it.
public struct Hotkey: Sendable, Equatable {
    public let chord: KeyChord

    public init(_ key: Key, _ modifiers: Set<Modifier>) { chord = KeyChord(key, modifiers) }

    /// ⌃⌥⌘Space. Control, Option and Command together are no system shortcut (Spotlight is ⌘Space, input sources
    /// ⌃Space and ⌃⌥Space, the character viewer ⌃⌘Space, Finder search ⌥⌘Space) and no common launcher's default
    /// (Alfred and Raycast take ⌥Space, 1Password ⇧⌘Space).
    public static let defaultKey = Hotkey(.space, [.control, .option, .command])

    /// Carbon's `kVK_*` code for the key.
    public var carbonKeyCode: UInt32 { UInt32(chord.key.keyCode) }

    /// Carbon's modifier mask: `cmdKey` 0x100, `shiftKey` 0x200, `optionKey` 0x800, `controlKey` 0x1000.
    public var carbonModifiers: UInt32 {
        var mask: UInt32 = 0
        if chord.modifiers.contains(.command) { mask |= 0x100 }
        if chord.modifiers.contains(.shift) { mask |= 0x200 }
        if chord.modifiers.contains(.option) { mask |= 0x800 }
        if chord.modifiers.contains(.control) { mask |= 0x1000 }
        return mask
    }

    /// The shortcut as a Mac menu shows it: ⌃⌥⇧⌘ in that order, then the key.
    public var display: String {
        let order: [(Modifier, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let mods = order.filter { chord.modifiers.contains($0.0) }.map(\.1).joined()
        let key: String
        switch chord.key {
        case .space: key = "Space"
        case .zero, .one, .two, .three, .four, .five, .six, .seven, .eight, .nine: key = Self.digit(chord.key)
        default: key = chord.key.rawValue.uppercased()
        }
        return mods + key
    }

    private static func digit(_ key: Key) -> String {
        let digits: [Key] = [.zero, .one, .two, .three, .four, .five, .six, .seven, .eight, .nine]
        return String(digits.firstIndex(of: key) ?? 0)
    }

    /// The config key `commandBarHotkey`, read: on with a shortcut, off, or the default with the one line that says why
    /// the value was not taken.
    public enum Setting: Sendable, Equatable {
        case on(Hotkey)
        case off
        case fallback(Hotkey, line: String)

        public var hotkey: Hotkey? {
            switch self {
            case .on(let h), .fallback(let h, _): h
            case .off: nil
            }
        }
    }

    /// Keys that are typing, not a shortcut.
    private static let refusedKeys: Set<Key> = [.return, .tab, .delete, .forwardDelete, .escape, .up, .down, .left, .right,
                                               .home, .end, .pageUp, .pageDown]
    /// System shortcuts a registration would take over.
    private static let systemShortcuts: [Hotkey] = [
        Hotkey(.space, [.command]), Hotkey(.space, [.control]), Hotkey(.space, [.control, .option]),
        Hotkey(.space, [.control, .command]), Hotkey(.space, [.option, .command]), Hotkey(.tab, [.command]),
        Hotkey(.q, [.command]), Hotkey(.w, [.command]), Hotkey(.h, [.command]), Hotkey(.m, [.command]),
        Hotkey(.q, [.control, .command]), Hotkey(.three, [.shift, .command]), Hotkey(.four, [.shift, .command]),
        Hotkey(.five, [.shift, .command]), Hotkey(.f, [.control, .command]),
    ]

    /// Reads "control+option+command+space" (case and spaces ignored; `ctrl`, `opt`, `alt`, `cmd` and ⌃ ⌥ ⇧ ⌘ also
    /// work). nil is the default; "off" or "" registers nothing. A value that is not one key with Control or Command
    /// (macOS 15 refuses Option-only hotkeys), names a key that is typing, or takes a system shortcut is the default.
    public static func setting(_ configured: String?) -> Setting {
        guard let configured else { return .on(defaultKey) }
        let raw = configured.trimmingCharacters(in: .whitespaces)
        if raw.isEmpty || raw.lowercased() == "off" { return .off }
        func fallback(_ why: String) -> Setting {
            .fallback(defaultKey, line: "commandBarHotkey \"\(String(raw.prefix(40)))\" \(why): using \(defaultKey.display)")
        }
        var mods: Set<Modifier> = []
        var key: Key?
        for part in raw.lowercased().split(separator: "+", omittingEmptySubsequences: false) {
            let word = part.trimmingCharacters(in: .whitespaces)
            switch word {
            case "cmd", "command", "⌘": mods.insert(.command)
            case "ctrl", "control", "⌃": mods.insert(.control)
            case "opt", "option", "alt", "⌥": mods.insert(.option)
            case "shift", "⇧": mods.insert(.shift)
            default:
                guard key == nil, let named = Key.named(word) else { return fallback("is not a shortcut") }
                key = named
            }
        }
        guard let key else { return fallback("names no key") }
        guard mods.contains(.command) || mods.contains(.control) else { return fallback("needs Control or Command") }
        guard !refusedKeys.contains(key) else { return fallback("uses a key that is typing") }
        let hotkey = Hotkey(key, mods)
        guard !systemShortcuts.contains(hotkey) else { return fallback("is a macOS shortcut") }
        return .on(hotkey)
    }
}
