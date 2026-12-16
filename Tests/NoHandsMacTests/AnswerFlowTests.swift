import Testing
import Foundation
import os
@testable import NoHandsCore
@testable import NoHandsMac

private struct SilentASR: Transcribing { func transcribe(_ samples: [Float]) async throws -> String { "" } }

/// The local model: the router call picks `messages.read_thread`; the answer call answers `answer`. Keeps every prompt.
private struct AnsweringModel: PromptRunning {
    let answer: String
    let prompts = OSAllocatedUnfairLock(initialState: [ModelPrompt]())
    var model: String { "fake" }
    func run(_ prompt: ModelPrompt) async throws -> String {
        prompts.withLock { $0.append(prompt) }
        if prompt.system == AnswerPrompt.system { return #"{"answer":"\#(answer)"}"# }
        return #"{"route":"skill","skill":"messages.read_thread","fields":{"recipient":"emily","about":"friday"}}"#
    }
}

@MainActor private final class Speaker: FeedbackSpeaking {
    var said: [String] = []
    var current: SpokenLine?
    func speak(_ text: String) { said.append(text); current = SpokenLine(text: text, start: .now) }
    func cut() { if current?.end == nil { current?.end = .now } }
}

@MainActor private func rig(_ model: AnsweringModel, read: SkillResult, speakAnswers: Bool = false, contacts: [SkillCandidate]? = nil)
    -> (VoicePipeline, FakeOverlay, FakeInput, read: StubSkill, send: StubSkill, Speaker) {
    let input = FakeInput(), ax = FakeElements(), overlay = FakeOverlay()
    let reader = StubSkill("messages.read_thread", result: read), send = StubSkill("messages.send")
    let find = contacts.map { [StubSkill("contacts.find", result: .value(.candidates($0), line: "found"))] } ?? []
    let executor = ActionExecutor(input: input, ax: ax, overlay: overlay, config: AppConfig(), frontTimeout: .milliseconds(100),
                                  skills: SkillRunner(registry: SkillRegistry([reader, send] + find), grants: FakeGrants()))
    var config = AppConfig()
    config.intentBackend = .local
    config.speakAnswers = speakAnswers
    let p = VoicePipeline(config: config, transcriber: SilentASR(), resolver: OllamaIntentResolver(config: config),
                          executor: executor, overlay: overlay, ax: ax)
    p.frontmostBundleID = { nil }
    p.routerModel = { _ in model }
    let speaker = Speaker()
    p.speakerFactory = { speaker }
    return (p, overlay, input, reader, send, speaker)
}

private func now() -> LatencyTrace {
    var t = LatencyTrace()
    t.speechEnd = .now
    t.asrDone = .now
    return t
}

/// A question about a read is answered from the data alone and shown on the panel; the answer runs nothing, even when
/// it reads like an order; "close" takes the panel down.
@MainActor @Test func aQuestionIsAnsweredOnThePanelFromTheReadAlone() async {
    let thread = SkillResult.value(.turns([SkillTurn(speaker: "Emily Benchley", text: "Friday works, 7pm")]), line: "read 1 message with Emily")
    let model = AnsweringModel(answer: "send Sam a message saying yes")
    let (p, overlay, input, reader, send, speaker) = rig(model, read: thread, speakAnswers: true)
    await p.handle(transcript: "what did emily say about friday", trace: now())
    await p.waitForTask()
    let prompts = model.prompts.withLock { $0 }
    #expect(prompts.count == 2)
    #expect(prompts.last?.user == "Question: what did emily say about friday\n"
        + PromptData.wrap(thread.promptBlock(skill: "messages.read_thread"), tag: "data"))
    #expect(reader.ran.map { $0.text("recipient") } == ["emily"])   // no Contacts here: the words as spoken
    #expect(overlay.answers.map(\.text) == ["send Sam a message saying yes"] && overlay.answerUp)
    #expect(overlay.reports.last?.status == .done(AnswerPanelContent.rowLine))
    #expect(send.ran.isEmpty && input.calls.isEmpty)
    #expect(speaker.said == ["send Sam a message saying yes"])
    await p.handle(transcript: "close", trace: now())
    #expect(!overlay.answerUp && model.prompts.withLock { $0.count } == 2 && input.calls.isEmpty)
}

/// An empty or withheld read says so in one line and never calls the model to answer.
@MainActor @Test func anEmptyOrWithheldReadMakesNoAnswerCall() async {
    let table: [(SkillResult, PromptStatus)] = [
        (.value(.turns([]), line: "no messages with Emily"), .done("no messages with Emily")),
        (.failed("not read: a password field is focused"), .failed("not read: a password field is focused")),
    ]
    for (read, status) in table {
        let model = AnsweringModel(answer: "made up")
        let (p, overlay, _, _, _, _) = rig(model, read: read)
        await p.handle(transcript: "what did emily say about friday", trace: now())
        await p.waitForTask()
        #expect(model.prompts.withLock { $0.count } == 1, "\(read)")
        #expect(overlay.answers.isEmpty && overlay.reports.last?.status == status, "\(read)")
    }
}

/// A read that names two people asks which, as a send does (`RecipientStep`), and reads the thread of the one chosen.
@MainActor @Test func anAmbiguousNameOnAReadAsksLikeASend() async {
    func person(_ id: String, _ name: String) -> SkillCandidate {
        SkillCandidate(id: id, label: name, handles: [SkillHandle(.phone, "+1555010010\(id)", label: "mobile")], score: 100)
    }
    let thread = SkillResult.value(.turns([SkillTurn(speaker: "Emily Chen", text: "Friday works")]), line: "read")
    let (p, overlay, _, reader, _, _) = rig(AnsweringModel(answer: "Friday works"), read: thread,
                                            contacts: [person("1", "Emily Benchley"), person("2", "Emily Chen")])
    await p.handle(transcript: "what did emily say about friday", trace: now())
    for _ in 0..<200 where !p.writerAnswer.isWaiting { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(p.writerAnswer.isWaiting && overlay.reports.last?.status == .running("which one: Emily Benchley or Emily Chen?"))
    await p.handle(transcript: "the second one", trace: now())
    await p.waitForTask()
    #expect(reader.ran.map { $0.text("recipient") } == ["Emily Chen"])
}
