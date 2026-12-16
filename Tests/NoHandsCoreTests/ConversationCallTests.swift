import Testing
import Foundation
@testable import NoHandsCore

@Test func toolCallsDecodeThroughTheActionDecoderOrAreRejected() {
    let table: [(String, String, ConversationCall)] = [
        ("act", #"{"kind":"click","target_kind":"label","target_number":4}"#, .act(.click(.label(4), button: .left, count: 1), expect: nil)),
        ("act", #"{"kind":"type_text","text":"hi","expect":{"focused_value":"hi","url":""}}"#,
         .act(.typeText("hi"), expect: ExpectedOutcome(focusedValue: "hi"))),
        ("act", #"{"kind":"show_grid","expect":{}}"#, .act(.showGrid, expect: nil)),
        ("act", #"{"kind":"explode"}"#, .rejected("action (\"explode\") could not be read")),
        ("act", #"{"kind":"type_text","text":"   "}"#, .rejected("action (\"type_text\") could not be read")),
        ("act", #"{"kind":"show_grid","expect":{"colour":"red"}}"#, .rejected("expect has an unknown field (colour)")),
        ("act", #"{"kind":"show_grid","expect":{"url":3}}"#, .rejected("expect field url is not text")),
        ("act", #"{"kind":"show_grid","expect":"Inbox"}"#, .rejected("expect is not an object")),
        ("act", #"{"kind":"click","#, .rejected("input was not a JSON object")),
        ("done", #"{"summary":"Opened the inbox"}"#, .done("Opened the inbox")),
        ("done", #"{}"#, .done("done")),
        ("stuck", #"{"reason":"no inbox"}"#, .stuck("no inbox")),
        ("ask_user", #"{"question":"Which one?"}"#, .ask("Which one?")),
        ("ask_user", #"{"question":" "}"#, .rejected("ask_user needs a question")),
        // An answer is not cut at the 200 characters of the other texts (plan C6).
        ("answer", #"{"text":"\#(String(repeating: "a", count: 300))"}"#, .answer(String(repeating: "a", count: 300))),
        ("answer", #"{"text":""}"#, .rejected("answer needs text")),
        ("rm", #"{}"#, .rejected("unknown tool")),
    ]
    for (name, input, want) in table {
        #expect(ConversationCall.decode(name: name, input: input) == want, "\(name) \(input)")
    }
}

@Test func expectationsAreCheckedOnTheFreshScreen() {
    var screen = ScreenObservation(app: "Mail", windowTitle: "Inbox – 3 messages", url: "https://mail.example.com/inbox", mode: .command,
                                   elements: [ObservedElement(number: 1, role: "AXButton", title: "Compose")])
    let table: [(ExpectedOutcome, ExpectedOutcome.Verdict)] = [
        (ExpectedOutcome(windowTitle: "inbox"), .met),
        (ExpectedOutcome(windowTitle: "Sent"), .missed("window title does not contain \"Sent\"")),
        (ExpectedOutcome(url: "/inbox", element: "compose"), .met),
        (ExpectedOutcome(url: "/sent"), .missed("address does not contain \"/sent\"")),
        (ExpectedOutcome(element: "Reply"), .missed("no element named \"Reply\"")),
        (ExpectedOutcome(focusedValue: "hi"), .unchecked("no focused field to check \"hi\" against")),
    ]
    for (expect, verdict) in table { #expect(expect.check(screen) == verdict, "\(expect)") }
    screen.elements.append(ObservedElement(number: 2, role: "textfield", title: "To", value: "hi there", states: ["focused"]))
    #expect(ExpectedOutcome(focusedValue: "HI").check(screen) == .met)
    #expect(ExpectedOutcome(focusedValue: "bye").check(screen) == .missed("focused field does not contain \"bye\""))
}

/// The conversation answers a question (plan C6); the classic one-shot prompt keeps its ignore rule unchanged.
@Test func theConversationAnswersQuestionsAndTheClassicPromptIsUnchanged() {
    let system = ConversationPrompt.system(for: .native)
    #expect(system.contains(ConversationPrompt.answerRule) && !system.contains(IntentSchema.ignoreRule))
    #expect(IntentSchema.systemPrompt.contains("\n" + IntentSchema.ignoreRule + "\n3. "))
}
