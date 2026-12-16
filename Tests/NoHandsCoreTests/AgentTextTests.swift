import Testing
@testable import NoHandsCore

/// Plan A4: the status row stays one line whatever the agent harness's model writes: whole when it fits, else its first
/// sentence, else cut at a word.
@Test func theRowShowsTheWholeTextItsFirstSentenceOrAWordCut() {
    let long = String(repeating: "word ", count: 30)
    let table: [(String, String, Bool)] = [
        ("Sent the message to Emily.", "Sent the message to Emily.", true),
        ("Moved the meeting to Friday at 3. " + long, "Moved the meeting to Friday at 3.", false),
        ("Dr. Who " + long, String(String(("Dr. Who " + long).prefix(99)).split(separator: " ").dropLast().joined(separator: " ")) + "…", false),
        (String(repeating: "x", count: 150), String(repeating: "x", count: 99) + "…", false),
    ]
    for (text, line, whole) in table {
        let row = AgentText.row(text)
        #expect(row.line == line && row.whole == whole, "\(text.prefix(20))")
        #expect(row.line.count <= AgentText.rowLimit)
    }
}

/// Plan A4: `done`, `stuck` and `ask_user` keep the classic loop's 200 characters there; the agent harness's tools take
/// the longer limits, cleared of line breaks and control characters.
@Test func theAgentHarnessTakesLongerTerminalTextStillCleared() {
    let text = String(repeating: "a", count: 300) + "\nnext\u{0007}line"
    for (tool, field, limit) in [("done", "summary", AgentText.doneLimit), ("stuck", "reason", AgentText.stuckLimit),
                                 ("ask_user", "question", AgentText.questionLimit)] {
        let input = "{\"\(field)\":\"\(text.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\u{0007}", with: "\\u0007"))\"}"
        func said(_ call: ConversationCall) -> String? {
            switch call { case .done(let s), .stuck(let s), .ask(let s): s; default: nil }
        }
        #expect(said(ConversationCall.decode(name: tool, input: input))?.count == 200, "\(tool)")
        let agent = said(AgentTools.decode(name: tool, input: input))
        #expect(agent == String(repeating: "a", count: 300) + " next line" && limit > 310, "\(tool)")
    }
}
