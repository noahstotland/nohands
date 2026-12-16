import Testing
import Foundation
import NoHandsCore
@testable import NoHandsMac

private struct Silence: Transcribing { func transcribe(_ samples: [Float]) async throws -> String { "" } }

@MainActor private func whenOpen(_ card: DraftCardConsent) async {
    for _ in 0..<200 where !card.isOpen { try? await Task.sleep(for: .milliseconds(5)) }
}

/// The invariant (plan C4): a composed send runs only after the card showed its text, and what is sent is the text the
/// card showed last. Real card logic under the real `SkillRunner`; only the overlay, the model and the skill are fakes.
@MainActor @Test func aComposedSendRunsOnlyWithTheTextTheCardLastShowed() async {
    let fields: [String: Any] = ["skill": "messages.send", "fields": ["recipient": "emily", "body": "i am late",
                                                                            "wording": "reported"]]
    let send = try! SkillCall.decode(fields, catalog: SkillCatalog.all)
    // (name, the overlay can show a card, what the user does once it is up, the body that ran, or nil for nothing sent)
    let rows: [(String, Bool, (DraftCardConsent) -> Void, String?)] = [
        ("silence: sent when the countdown ends", true, { _ in }, "i am late"),
        ("send it", true, { _ = $0.hear("send it") }, "i am late"),
        ("stop inside the countdown", true, { $0.stop() }, nil),
        ("spoken cancel", true, { _ = $0.hear("cancel") }, nil),
        ("an edit: the rewritten text is sent", true, { _ = $0.hear("shorter") }, "Running late."),
        ("words that are no phrase never send", true, { _ = $0.hear("what about lunch") }, nil),
        ("no card on screen: nothing sent", false, { _ in }, nil),
    ]
    for (name, canShow, act, sent) in rows {
        let overlay = FakeOverlay()
        overlay.canShowCard = canShow
        let rewriter = FakeRewriter(.success("Running late."))
        let card = DraftCardConsent(overlay: overlay, rewriter: { rewriter })
        card.tick = .milliseconds(10)
        let stub = StubSkill("messages.send")
        let runner = SkillRunner(registry: SkillRegistry([stub]), grants: FakeGrants(),
                                 policy: SkillPolicy(byClass: [.sends: .countdown], countdown: .milliseconds(150)))
        let run = Task { @MainActor in await runner.run(send, consent: card) }
        await whenOpen(card)
        act(card)
        // A row that never sends would wait a minute for "send it": stop it once its countdown would have ended.
        try? await Task.sleep(for: .milliseconds(400))
        card.stop()
        _ = await run.value
        #expect(stub.ran.map { $0.text("body") } == (sent.map { [$0] } ?? []), "\(name)")
        if let sent { #expect(overlay.cards.last?.text == sent, "\(name): the text sent is the text shown last") }
        #expect(!overlay.cardUp && !card.isOpen, "\(name): the card closes")
        if name.hasPrefix("an edit") { #expect(rewriter.calls.map(\.how) == [.style(.shorter)] && rewriter.calls.first?.text == "i am late") }
    }
}

/// While the card is up the pipeline hands it speech first, with or without a task: a command phrase is not run, and a
/// spoken stop cancels it like a task.
@MainActor @Test func thePipelineSendsSpeechToTheCardFirstAndStopCancelsIt() async {
    let rows: [(String, DraftAnswer?)] = [
        ("stop", .cancel), ("abort", .cancel), ("send it", .send(finalText: "on my way")), ("click", nil), ("start dictating", nil),
    ]
    for (spoken, want) in rows {
        let input = FakeInput(), overlay = FakeOverlay()
        let executor = ActionExecutor(input: input, ax: FakeElements(), overlay: overlay, config: AppConfig(), audio: FakeAudio())
        let p = VoicePipeline(config: AppConfig(), transcriber: Silence(), resolver: nil, executor: executor, overlay: overlay,
                              ax: FakeElements())
        p.frontmostBundleID = { nil }
        let card = p.skillConsent
        let shown = Task { @MainActor in
            await card.presentDraft(SkillDraft(skill: "messages.send", recipient: "Sam", text: "on my way"), sendAfter: nil)
        }
        await whenOpen(card)
        var t = LatencyTrace()
        t.speechEnd = .now
        await p.handle(transcript: spoken, trace: t)
        if want == nil {
            #expect(card.isOpen && p.mode == .command && input.calls.isEmpty, "\(spoken): not run as a command")
            card.stop()
        }
        #expect(await shown.value == want ?? .cancel, "\(spoken)")
    }
}
