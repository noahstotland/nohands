import Testing
import CoreGraphics
import NoHandsCore
@testable import NoHandsMac

private struct NoSpeech: Transcribing { func transcribe(_ samples: [Float]) async throws -> String { "" } }

@MainActor @Test func theElementNamesAreTheKeptReadOnlyWhileItIsFreshAndAppsWaitForTheInstalledScan() async {
    let save = UIElementInfo(id: 1, frame: CGRect(x: 100, y: 100, width: 80, height: 30), title: "Save", role: "AXButton")
    let e = FakeElements(), w = FakeWatcher()
    e.elements = [save]
    let x = ActionExecutor(input: FakeInput(), ax: e, overlay: FakeOverlay(), config: AppConfig(), audio: FakeAudio(), watcher: w)
    let p = VoicePipeline(config: AppConfig(), transcriber: NoSpeech(), resolver: nil, executor: x, overlay: FakeOverlay(), ax: e)
    // (what happens after "show numbers" kept a read, whether "save" is a known element then)
    let table: [(String, () -> Void, Bool)] = [
        ("fresh", {}, true),
        ("a notice", { w.notice() }, false),
        ("another app in front", { w.front = 9 }, false),
        ("too old", { w.advance(NoticeLog.keptMaxAgeMs + 1) }, false),
    ]
    for (name, change, known) in table {
        w.front = 7
        _ = await x.execute([.hideOverlay, .showLabels])
        change()
        #expect(p.knownTargets.current().elements?.contains("save") == (known ? true : nil), "\(name)")
    }
    _ = await x.execute([.scroll(.down, amount: 3)])                            // a scroll drops the kept read
    w.front = 7
    #expect(p.knownTargets.current().elements == nil)

    p.knownTargets.setRunning(["Safari"])
    #expect(p.knownTargets.current().apps == nil)                              // running apps alone are not enough
    p.knownTargets.setInstalled(["Safari", "Safari Technology Preview"])
    #expect(p.knownTargets.current().apps == ["safari", "safari technology preview"])
}

private struct Menu: MenuReadable {
    var name: String? = ""
    var items: [Menu]? = []
    func title() -> String? { name }
    func children() -> [Menu]? { items }
}

@Test func theKnownMenuNamesComeFromEveryMenuLevelAndACutShortOrFailedWalkGivesNone() {
    let find = Menu(name: "Find", items: [Menu(items: [Menu(name: "Find…"), Menu(name: "Find Next")])])
    let edit = Menu(name: "Edit", items: [Menu(items: [Menu(name: "Undo"), Menu(), find])])
    let bar = Menu(items: [Menu(name: "Apple", items: [Menu(items: [Menu(name: "Shut Down…")])]), edit])
    let entries = KnownTargetSources.menuEntries(menuBar: bar)
    #expect(entries.map(KnownTargets.menuNames) == ["Undo", "Find…", "Find Next"])
    #expect(entries?.last?.path == ["Edit", "Find"])
    #expect(KnownTargetSources.menuEntries(menuBar: bar, budget: .zero) == nil)
    let timedOut = Menu(name: "View", items: [Menu(items: nil)])                // the View menu's items did not answer
    #expect(KnownTargetSources.menuEntries(menuBar: Menu(items: [Menu(name: "Apple"), edit, timedOut])) == nil)
}
