import Testing
import CoreGraphics
import Foundation
@testable import NoHandsCore

@Test func aTeachRequestIsAskingToBeShownNeverToHaveItDone() {
    let table: [(String, String?)] = [
        ("teach me how to add a reminder", "add a reminder"),
        ("Can you show me how to bookmark this page?", "bookmark this page"),
        ("please walk me through adding a signature in Mail", "adding a signature in mail"),
        ("teach me to see the size of a file", "see the size of a file"),
        ("show me the downloads folder", nil),
        ("add a reminder to teach me how to cook", nil),
        ("show me how to", nil),
        ("walk the dog", nil),
    ]
    for (said, topic) in table { #expect(TeachRequest.topic(said) == topic, "\(said)") }
}

@Test func aTeachStepIsControlledOnlyByItsOwnWords() {
    let table: [(String, TeachControl?)] = [
        ("next", .next), ("Okay, next step.", .next), ("I did it", .next),
        ("skip this step please", .skip), ("do it for me", .doIt), ("you do it", .doIt),
        ("stop", .stop), ("never mind", .stop),
        ("do it for me and then send it to emily", nil), ("where is the button", nil), ("next to the red one", nil),
    ]
    for (said, control) in table { #expect(TeachControl.parse(said) == control, "\(said)") }
}

@Test func theTeachWalkMovesOnlyFromAWaitingStep() {
    typealias E = TeachWalk.Event
    // (events, final state, step, the last event taken)
    let table: [([E], TeachWalk.State, Int, Bool)] = [
        ([.point, .show], .waiting, 1, true),
        ([.show, .learnerDid], .advanced, 1, true),
        ([.show, .control(.skip), .point], .pointing, 2, true),
        ([.show, .control(.doIt), .show], .waiting, 2, true),
        ([.show, .control(.next), .learnerDid], .advanced, 1, false),   // done once: a second advance is not a step
        ([.learnerDid], .pointing, 1, false),                           // nothing shown yet
        ([.show, .control(.stop), .show], .done, 1, false),
        ([.point, .finish], .done, 1, true),
    ]
    for (events, state, step, last) in table {
        var walk = TeachWalk()
        var took = true
        for e in events { took = walk.apply(e) }
        #expect(walk.state == state && walk.step == step && took == last, "\(events)")
    }
}

@Test func aTeachStepAdvancesOnItsExpectOrTheUsersInputAndAChange() {
    func screen(_ titles: [String]) -> ScreenObservation {
        ScreenObservation(app: "Reminders", windowTitle: "Reminders", mode: .command,
                          elements: titles.enumerated().map { ObservedElement(number: $0.offset + 1, role: "AXButton", title: $0.element) })
    }
    let before = screen(["Add"]), after = screen(["Add", "New Reminder"])
    let expect = ExpectedOutcome(element: "New Reminder")
    let table: [(ExpectedOutcome?, ScreenObservation, ScreenObservation, Bool, TeachAdvance.Why?)] = [
        (expect, before, after, false, .expected),
        (expect, after, after, true, nil),           // already showing when the step was shown: not the user's doing
        (nil, before, after, true, .learner),
        (nil, before, after, false, nil),            // the screen changed by itself
        (nil, before, before, true, nil),            // the user moved the pointer; nothing changed
        (ExpectedOutcome(element: "Nope"), before, after, true, .learner),
    ]
    for (i, (e, b, n, acted, why)) in table.enumerated() {
        #expect(TeachAdvance.decide(expect: e, before: b, now: n, learnerActed: acted) == why, "row \(i)")
    }
}

@Test func aTeachRequestOffersNoActionAndTheDecoderRefusesOne() throws {
    let builder = ConversationRequestBuilder(agent: AgentSettings(), harness: .native, teach: true)
    let names = try #require(builder.tools.foundationObject as? [[String: Any]]).compactMap { $0["name"] as? String }
    #expect(Set(names) == AgentTools.teachOffered && !builder.pixels && builder.systemText.contains("# Teach mode"))
    let refused: [(String, String, String?)] = [
        ("click", #"{"number":1}"#, nil), ("type_text", #"{"text":"hi"}"#, nil), ("press_key", #"{"key":"return"}"#, nil),
        ("messages__send", #"{"recipient":"emily","body":"x"}"#, nil), ("answer", #"{"text":"x"}"#, nil),
        ("left_click", #"{"coordinate":[10,10]}"#, "computer"),
        ("show_step", #"{"line":"Click it.","do_it":{"tool":"messages__send","input":{}}}"#, nil),
        ("show_step", #"{"line":"Click it.","do_it":{"tool":"click","input":{"number":1,"x":3}}}"#, nil),
        ("annotate", #"{"shape":"label","number":1}"#, nil),
        ("annotate", #"{"shape":"circle","number":1,"x":3,"y":4}"#, nil),
    ]
    for (name, input, set) in refused {
        guard case .rejected = builder.decode(ToolCall(id: "a", name: name, input: input, toolset: set)) else {
            Issue.record("\(name) \(input) ran in teach mode"); continue
        }
    }
    // Outside teach mode the teach tools are not tools at all.
    let everyday = ConversationRequestBuilder(agent: AgentSettings(), harness: .native)
    #expect(everyday.decode(ToolCall(id: "a", name: "show_step", input: #"{"line":"x"}"#)) == .rejected("unknown tool"))
    // The one acting path: do_it, decoded through the screen tool's own reader.
    let step = builder.decode(ToolCall(id: "a", name: "show_step",
                                       input: #"{"line":"Click\nReload.","do_it":{"tool":"click","input":{"number":2}}}"#))
    #expect(step == .showStep(TeachStep(line: "Click Reload.", doIt: IntentDecoder.action(from: ["kind": "click", "target_kind": "label", "target_number": 2]))))
}

@Test func aMarkLandsOnItsTargetAndItsLabelIsPlainText() {
    let shot = StepScreenshot(jpeg: Data(), imageSize: CGSize(width: 200, height: 150),
                              windowFrame: CGRect(x: 100, y: 100, width: 400, height: 300), app: "Safari")
    let labels = [3: UIElementInfo(id: 3, frame: CGRect(x: 10, y: 20, width: 30, height: 40), title: "Add", role: "AXButton")]
    let table: [(TeachMark.Target, StepScreenshot?, CGRect?)] = [
        (.element(3), nil, CGRect(x: 10, y: 20, width: 30, height: 40)),
        (.element(4), shot, nil),
        (.point(CGPoint(x: 50, y: 50)), shot, CGRect(x: 178, y: 178, width: 44, height: 44)),
        (.point(CGPoint(x: 250, y: 50)), shot, nil),
        (.point(CGPoint(x: 50, y: 50)), nil, nil),
    ]
    for (target, s, frame) in table {
        let got = try? TeachMark(shape: .circle, target: target).screenMark(labels: labels, shot: s).get()
        #expect(got?.frame == frame, "\(target)")
    }
    #expect(TeachMark.label("Click\nhere\u{0007} now") == "Click here now")
    #expect(TeachMark.label(String(repeating: "a", count: 90))?.count == TeachMark.labelLimit)
    #expect(TeachMark.label(" \n ") == nil)
}
