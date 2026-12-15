import Testing
@testable import NoHandsCore

/// Fake layouts, a few codes each: what the key at that ANSI position types.
private let azerty = KeyLayout(outputs: [
    0: .init(plain: "q", command: "q"), 12: .init(plain: "a", command: "a"), 13: .init(plain: "z", command: "z"),
    18: .init(plain: "&", shift: "1", command: "&"), 47: .init(plain: ":", shift: "/", command: ":"),
])
private let dvorak = KeyLayout(outputs: [8: .init(plain: "j", command: "j"), 34: .init(plain: "c", command: "c")])
/// "Dvorak - QWERTY ⌘": Dvorak letters, QWERTY with command held.
private let dvorakQwertyCommand = KeyLayout(outputs: [8: .init(plain: "j", command: "c"), 34: .init(plain: "c", command: "i")])
/// The keypad's 1 (code 83) types the same character as the top row's.
private let keypad = KeyLayout(outputs: [18: .init(plain: "1"), 83: .init(plain: "1")])

@Test func keysFollowTheActiveLayout() {
    let table: [(layout: KeyLayout, name: String, key: Key, mods: Set<Modifier>, code: UInt16, adds: Set<Modifier>)] = [
        (.ansi, "ansi", .a, [.command], 0, []),
        (.ansi, "ansi", .slash, [], 44, []),
        (azerty, "azerty", .a, [.command], 12, []),                // select all is not command-Q
        (azerty, "azerty", .q, [.command], 0, []),
        (azerty, "azerty", .one, [.command], 18, []),              // shortcut: the 1 key, no shift added
        (azerty, "azerty", .slash, [], 47, [.shift]),              // typed: needs shift on this layout
        (azerty, "azerty", .return, [.command], 36, []),           // no character: same place everywhere
        (azerty, "azerty", .w, [.command], 13, []),                // not on the table: ANSI position
        (dvorak, "dvorak", .c, [.command], 34, []),
        (dvorakQwertyCommand, "dvorak-qwerty", .c, [.command], 8, []),
        (dvorakQwertyCommand, "dvorak-qwerty", .c, [], 34, []),
        (keypad, "keypad", .one, [], 18, []),
    ]
    for row in table {
        let s = row.layout.stroke(for: row.key, modifiers: row.mods)
        #expect(s == KeyStroke(code: row.code, adds: row.adds), "\(row.name) \(row.key) \(row.mods)")
    }
}
