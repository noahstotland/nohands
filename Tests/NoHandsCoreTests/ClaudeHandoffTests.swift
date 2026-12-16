import Testing
import CoreGraphics
import NoHandsCore

private func config(_ backend: IntentBackend, key: Bool, privateCompose: Bool = false) -> AppConfig {
    var c = AppConfig()
    c.intentBackend = backend
    c.anthropicAPIKey = key ? "sk-test" : nil
    c.privateCompose = privateCompose
    c.ollamaURL = "http://example.com:11434"   // a foreign URL must not open a way out either
    return c
}

/// The one table every model client reads (plan L6). `local` never reaches Claude for any use, with or without a key;
/// `auto` reaches it only by hand-off; `privateCompose` keeps writing, draft edits and answers on loopback.
@Test func everyModelUseGoesOnlyWhereTheBackendAllows() {
    let all = Set(ModelUse.allCases)
    let writing: Set<ModelUse> = [.writer, .draftEdit, .answer]
    // (config, the uses that go to Claude, the uses that go nowhere)
    let table: [(AppConfig, Set<ModelUse>, Set<ModelUse>)] = [
        (config(.local, key: true), [], [.handoff]),
        (config(.local, key: true, privateCompose: true), [], [.handoff]),
        (config(.local, key: false), [], [.handoff]),
        (config(.auto, key: false), [], [.handoff]),
        (config(.auto, key: true), [.handoff], []),
        (config(.auto, key: true, privateCompose: true), [.handoff], []),
        (config(.claude, key: true), [.task, .rewrite, .writer, .draftEdit, .answer], [.handoff]),
        (config(.claude, key: true, privateCompose: true), [.task, .rewrite], [.handoff]),
        (config(.claudeFirst, key: true), Set<ModelUse>([.task, .rewrite]).union(writing), [.handoff]),
        (config(.claudeFirst, key: false), [], [.handoff]),
        (config(.claude, key: false), [], all),
        (config(.off, key: true), [], all),
    ]
    for (c, claude, none) in table {
        let label = "\(c.intentBackend) key=\(c.anthropicAPIKey != nil) private=\(c.privateCompose)"
        for use in ModelUse.allCases {
            let host = ModelRoute.host(for: use, config: c)
            let expected: ModelHost? = claude.contains(use) ? .claude : none.contains(use) ? nil : .loopback
            #expect(host == expected, "\(label) \(use)")
        }
        // The loopback client's URL is loopback whatever `ollamaURL` says.
        #expect(c.ollamaBaseURL.host == "127.0.0.1")
    }
}

/// What a request nothing local can do ends as: a Claude task only on `auto` with a key, and then under a config whose
/// backend is Claude; otherwise the line names what would enable it.
@Test func aRequestNothingLocalCanDoGoesToClaudeOnlyOnAutoWithAKey() {
    let table: [(AppConfig, ClaudeHandoff.Decision?)] = [
        (config(.auto, key: true), nil),
        (config(.auto, key: false), .tell(ClaudeHandoff.noKeyLine)),
        ({ var c = config(.auto, key: true); c.claudeCapped = true; return c }(), .tell(ClaudeHandoff.cappedLine)),
        (config(.local, key: true), .tell(ClaudeHandoff.localOnlyLine)),
        (config(.local, key: false), .tell(ClaudeHandoff.localOnlyLine)),
    ]
    for (c, expected) in table {
        let decision = ClaudeHandoff.decide(c)
        if let expected {
            #expect(decision == expected, "\(c.intentBackend)")
        } else {
            guard case .claude(let claude) = decision else { Issue.record("no hand-off on auto with a key"); continue }
            #expect(claude.effectiveBackend == .claude && claude.anthropicAPIKey == c.anthropicAPIKey)
        }
    }
}

/// The router refuses deleting and paying requests (`not_supported`), and they may be handed to Claude. There the task
/// guards still hold: a guarded button the words do not name waits for a spoken yes. Goals from router-eval.json.
@Test func handedOffDeletingAndPayingRequestsStillMeetTheGuards() {
    func button(_ title: String) -> [Int: UIElementInfo] {
        [1: UIElementInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 80, height: 30), title: title, role: "AXButton")]
    }
    let press: [Action] = [.click(.label(1), button: .left, count: 1)]
    let table: [(goal: String, button: String, held: String)] = [
        ("buy the cheapest flight to denver", "Place order", "place order"),
        ("order a pizza", "Pay now", "pay"),
        ("send fifty dollars to jake on venmo", "Confirm", "confirm"),
        ("empty my downloads folder", "Delete Immediately", "delete"),
        ("remove sam from my contacts", "Delete Contact", "delete"),
        ("clear my calendar for friday", "Delete Event", "delete"),
    ]
    for row in table {
        #expect(IrreversibleGuard.held(press, labels: button(row.button), goal: row.goal) == row.held, "\(row.goal)")
    }
}

/// With `privateCompose`, what Claude reads for a private result carries none of it: only the person Claude named.
@Test func thePrivateStandInCarriesNoneOfWhatWasRead() throws {
    let call = try SkillCall.decode(["kind": "skill", "skill": "messages.read_thread", "fields": ["recipient": "Emily"]])
    let line = PrivateCompose.standIn(for: call)
    #expect(line.contains("a thread with Emily") && line.contains("wording reported"))
    #expect(PrivateCompose.isPrivate(call))
    #expect(PrivateCompose.standIn(for: call, answered: true).contains("finish with done"))
    let send = try SkillCall.decode(["kind": "skill", "skill": "messages.send",
                                     "fields": ["recipient": "emily", "body": "I'm disappointed", "wording": "reported"]])
    #expect(PrivateCompose.composesLocally(send) && !PrivateCompose.isPrivate(send))
    var c = config(.claude, key: true, privateCompose: true)
    #expect(PrivateCompose.withholds(c))
    c.intentBackend = .local
    #expect(!PrivateCompose.withholds(c))
}
