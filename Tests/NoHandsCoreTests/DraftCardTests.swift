import Testing
@testable import NoHandsCore

@Test func draftCardPhrasesAreParsedAndNothingElseSends() {
    let table: [(String, DraftReply)] = [
        ("send it", .send), ("Send it.", .send), ("okay send it now", .send), ("go ahead and send it", .send),
        ("stop", .cancel), ("cancel", .cancel), ("No, don't send it.", .cancel), ("never mind", .cancel),
        ("shorter", .edit(.style(.shorter))), ("make it a bit shorter", .edit(.style(.shorter))),
        ("Softer.", .edit(.style(.softer))), ("more formal", .edit(.style(.formal))), ("make it more casual", .edit(.style(.casual))),
        ("add that I can talk tomorrow", .edit(.custom("add that I can talk tomorrow"))),
        ("Okay, add that I'll bring wine.", .edit(.custom("add that I'll bring wine"))),
        ("change Friday to Saturday", .edit(.custom("change Friday to Saturday"))),
        ("replace the time with six", .edit(.custom("replace the time with six"))),
        // None of the card's phrases: never a send.
        ("yes", .other), ("sounds good", .other), ("send", .send), ("sender", .other), ("send it to Sam instead", .other),
        ("add", .other), ("change Friday", .other), ("change to Saturday", .other), ("", .other), ("what time is it", .other),
    ]
    for (spoken, want) in table { #expect(DraftReply.parse(spoken) == want, "\(spoken)") }
}

@Test func draftCardSendsOnlyTheShownTextAndOnlyWhenAllowed() {
    let four: Duration = .seconds(4)
    // (name, sendAfter, writing, steps: event and the effect it must give, final phase)
    let rows: [(String, Duration?, Bool, [(DraftCardState.Event, DraftCardState.Effect)], DraftCardState.Phase)] = [
        ("silence with a countdown sends when it ends", four, false,
         [(.tick(.seconds(3)), .none), (.tick(.seconds(1)), .send("hi"))], .sent("hi")),
        ("stop inside the countdown sends nothing", four, false,
         [(.tick(.seconds(3)), .none), (.stop, .cancel), (.tick(.seconds(5)), .none), (.heard("send it"), .none)], .cancelled),
        ("spoken cancel sends nothing", four, false, [(.heard("don't send it"), .cancel)], .cancelled),
        ("send it sends at once", four, false, [(.tick(.seconds(1)), .none), (.heard("send it"), .send("hi"))], .sent("hi")),
        ("ask never sends on its own", nil, false,
         [(.tick(.seconds(30)), .none), (.heard("sounds good"), .none), (.tick(.seconds(59)), .none)], .waiting),
        ("ask gives up after a minute of silence", nil, false, [(.tick(.seconds(61)), .cancel)], .cancelled),
        ("ask sends on send it", nil, false, [(.heard("send it"), .send("hi"))], .sent("hi")),
        ("other speech stops the countdown", four, false,
         [(.heard("hmm wait for it"), .none), (.tick(.seconds(10)), .none)], .waiting),
        ("an edit pauses the countdown and restarts it on the new text", four, false,
         [(.tick(.seconds(3)), .none), (.heard("shorter"), .rewrite(text: "hi", .style(.shorter))), (.tick(.seconds(9)), .none),
          (.heard("send it"), .none), (.rewritten("hey"), .none), (.tick(.seconds(3)), .none), (.tick(.seconds(1)), .send("hey"))],
         .sent("hey")),
        ("stop while the model rewrites sends nothing, and the late rewrite is dropped", four, false,
         [(.heard("softer"), .rewrite(text: "hi", .style(.softer))), (.stop, .cancel), (.rewritten("hey"), .none)], .cancelled),
        ("a failed edit waits for send it with the text unchanged", four, false,
         [(.heard("shorter"), .rewrite(text: "hi", .style(.shorter))), (.editFailed("no model"), .none), (.tick(.seconds(9)), .none),
          (.heard("send it"), .send("hi"))], .sent("hi")),
        ("writing never sends, then counts down from the final text", four, true,
         [(.textArrived("he"), .none), (.heard("send it"), .none), (.tick(.seconds(9)), .none), (.written("hello"), .none),
          (.tick(.seconds(4)), .send("hello"))], .sent("hello")),
        ("an empty final text is not sent", four, true, [(.written("  "), .cancel)], .cancelled),
    ]
    for (name, after, writing, steps, end) in rows {
        var card = DraftCardState(recipient: "Emily", text: writing ? "" : "hi", sendAfter: after, writing: writing)
        for (n, (event, effect)) in steps.enumerated() {
            let got = card.handle(event)
            #expect(got == effect, "\(name), step \(n + 1)")
            if case .send(let t) = got { #expect(t == card.text, "\(name): sent text is the card's") }
        }
        #expect(card.phase == end, "\(name)")
    }
}
