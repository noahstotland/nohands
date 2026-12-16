import Testing
@testable import NoHandsCore

/// NH-399: what "read that" says, and the row line when it says nothing or only the start.
@Test func readAloudPlansTheSelection() {
    let long = String(repeating: "word ", count: 1_000)   // 5,000 characters
    let table: [(SelectionRead, ReadAloud)] = [
        (.text("  Hello there.\n"), .say("Hello there.", row: ReadAloud.reading)),
        (.text(" \n\t"), .refuse(ReadAloud.nothingSelected)),
        (.none, .refuse(ReadAloud.nothingSelected)),
        (.secure, .refuse(ReadAloud.passwordField)),
    ]
    for (read, expected) in table { #expect(ReadAloud.plan(read) == expected, "\(read)") }
    guard case .say(let text, let row) = ReadAloud.plan(.text(long)) else { Issue.record("long selection refused"); return }
    #expect(row == ReadAloud.readingStart)
    #expect(text.count <= ReadAloud.limit && text.hasSuffix("word"))   // cut on a whole word
}
