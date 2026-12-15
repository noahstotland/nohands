import Foundation

extension Key {
    /// The character the key types on a US layout; nil for keys that type none (Return, arrows, F-keys), which sit
    /// in the same place on every layout.
    public var character: Character? {
        switch self {
        case .zero: "0"
        case .one: "1"
        case .two: "2"
        case .three: "3"
        case .four: "4"
        case .five: "5"
        case .six: "6"
        case .seven: "7"
        case .eight: "8"
        case .nine: "9"
        case .minus: "-"
        case .equal: "="
        case .leftBracket: "["
        case .rightBracket: "]"
        case .semicolon: ";"
        case .quote: "'"
        case .comma: ","
        case .period: "."
        case .slash: "/"
        case .backslash: "\\"
        case .grave: "`"
        default: rawValue.count == 1 ? Character(rawValue) : nil
        }
    }
}

/// The virtual key to post for a key, and a modifier the layout needs on top of the chord's own.
public struct KeyStroke: Equatable, Sendable {
    public var code: UInt16
    public var adds: Set<Modifier>
    public init(code: UInt16, adds: Set<Modifier> = []) {
        self.code = code
        self.adds = adds
    }
}

/// What each virtual key types on one keyboard layout, read from the system by the Mac target. macOS matches a
/// shortcut by the character the active layout produces, so a key is sent as the code that types its character.
public struct KeyLayout: Equatable, Sendable {
    public struct Outputs: Equatable, Sendable {
        public var plain: String
        public var shift: String
        /// With command held: a "… - QWERTY ⌘" layout types QWERTY letters here.
        public var command: String
        public init(plain: String, shift: String = "", command: String = "") {
            self.plain = plain
            self.shift = shift
            self.command = command
        }
    }

    private let plain: [String: [UInt16]]
    private let shift: [String: [UInt16]]
    private let command: [String: [UInt16]]

    public init(outputs: [UInt16: Outputs]) {
        func index(_ layer: (Outputs) -> String) -> [String: [UInt16]] {
            var map: [String: [UInt16]] = [:]
            for (code, o) in outputs {
                let s = layer(o).lowercased()
                if !s.isEmpty { map[s, default: []].append(code) }
            }
            return map
        }
        plain = index(\.plain)
        shift = index(\.shift)
        command = index(\.command)
    }

    /// No table: every key goes to its ANSI position (`Key.keyCode`), as before layouts were read.
    public static let ansi = KeyLayout(outputs: [:])

    /// A chord with command, control or option is a shortcut: the code whose command layer (command held) or plain
    /// layer types the character, else the ANSI position (command-1 on AZERTY is command and the `&`/`1` key). A key
    /// with no modifiers is typed: plain layer, then shift layer (adding shift), then the ANSI position. Of several
    /// codes typing the character (the numeric keypad) the ANSI one wins, else the lowest.
    public func stroke(for key: Key, modifiers: Set<Modifier>) -> KeyStroke {
        guard let c = key.character.map({ String($0).lowercased() }) else { return KeyStroke(code: key.keyCode) }
        func pick(_ layer: [String: [UInt16]]) -> UInt16? {
            guard let codes = layer[c], !codes.isEmpty else { return nil }
            return codes.contains(key.keyCode) ? key.keyCode : codes.min()
        }
        if modifiers.contains(.command), let code = pick(command) { return KeyStroke(code: code) }
        if let code = pick(plain) { return KeyStroke(code: code) }
        if modifiers.isEmpty, let code = pick(shift) { return KeyStroke(code: code, adds: [.shift]) }
        return KeyStroke(code: key.keyCode)
    }
}
