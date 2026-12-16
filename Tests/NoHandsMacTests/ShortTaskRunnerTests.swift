import Testing
import Foundation
import NoHandsCore
@testable import NoHandsMac

private struct NoSteps: IntentResolving {
    func resolve(_ request: StepRequest) async throws -> IntentStep { throw IntentError.cancelled }
    func takeUsage() async -> [ClaudeUsage] { [] }
    func takeRetryAfter() async -> Duration? { nil }
    var conversation: (any ConversationTransport)? { nil }
}

/// A short task's choice runs through the task loop's `act`: a destructive menu item the model picks waits for a
/// spoken yes, as it does when a task step picks it, and nothing is pressed without one; a plain item is pressed.
@MainActor @Test func aShortTaskChoiceGoesThroughTheTaskGuards() async throws {
    // (request, the item the model picks, yes given, pressed indexes, how it ends)
    let table: [(String, Int, String?, [Int], (ShortTaskEnd) -> Bool)] = [
        ("pin the note", 2, nil, [], { if case .stopped = $0 { true } else { false } }),
        ("pin the note", 2, "yes", [0], { if case .done = $0 { true } else { false } }),
        ("pin the note", 1, nil, [1], { if case .done = $0 { true } else { false } }),
    ]
    for (request, pick, reply, pressed, ends) in table {
        let menus = FakeMenus([MenuEntry(title: "Delete Note", path: ["File"], enabled: true),
                               MenuEntry(title: "Pin Note", path: ["File"], enabled: true)])
        let ax = FakeElements(), overlay = FakeOverlay(), audio = FakeAudio()
        ax.front = "Notes"
        var config = AppConfig()
        config.settleMs = 0
        let executor = ActionExecutor(input: FakeInput(), ax: ax, overlay: overlay, config: config, audio: audio, menus: menus)
        let runner = TaskRunner(config: config, resolver: NoSteps(), executor: executor,
                                observer: ScreenObserver(ax: ax, maxElements: 40, audio: audio), overlay: overlay,
                                sleep: { d in if d == TaskRunner.answerTimeout { try? await Task.sleep(for: .seconds(30)) } })
        runner.frontmostBundleID = { nil }
        // "Pin Note" matches more words, so it is 1 and "Delete Note" is 2.
        let answer = #"{"answer":"pick","number":\#(pick),"value":""}"#
        let task = Task { try await runner.runShortTask(request: request, mode: .command, choose: { _ in answer }) }
        if pick == 2 {
            for _ in 0..<2000 where !runner.isAwaitingAnswer { await Task.yield() }
            #expect(runner.isAwaitingAnswer, "\(pick)")
            if let reply { runner.answer(reply) } else { runner.cancel() }
        }
        let end = try await task.value
        #expect(ends(end), "\(pick) \(reply ?? "stop"): \(end)")
        #expect(menus.pressed == pressed, "\(pick) \(reply ?? "stop")")
    }
}
