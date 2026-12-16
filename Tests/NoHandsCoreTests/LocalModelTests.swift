import Testing
@testable import NoHandsCore

@Test func pullLinesParse() {
    #expect(PullEvent.parse(line: #"{"status":"pulling manifest"}"#) == .progress(nil))
    #expect(PullEvent.parse(line: #"{"status":"downloading","total":200,"completed":50}"#) == .progress(0.25))
    #expect(PullEvent.parse(line: #"{"status":"success"}"#) == .success)
    #expect(PullEvent.parse(line: #"{"error":"no space left on device"}"#) == .error("no space left on device"))
    #expect(PullEvent.parse(line: "") == nil)
    #expect(PullEvent.parse(line: "not json") == nil)
    #expect(PullEvent.parse(line: #"{"total":0,"completed":0,"status":"x"}"#) == .progress(nil))
}

@Test func menuTextForEveryState() {
    let m = "qwen2.5:7b-instruct"
    #expect(LocalModelMenu.text(.notRunning, model: m, ollamaInstalled: true) == "Start Ollama")
    #expect(LocalModelMenu.text(.notRunning, model: m, ollamaInstalled: false) == "Install Ollama…")
    #expect(LocalModelMenu.text(.modelMissing, model: m, ollamaInstalled: true) == "Download local model (≈ 4.7 GB)")
    #expect(LocalModelMenu.text(.downloading(0.42), model: m, ollamaInstalled: true) == "Downloading local model… 42%")
    #expect(LocalModelMenu.text(.downloading(nil), model: m, ollamaInstalled: true) == "Downloading local model…")
    #expect(LocalModelMenu.text(.downloadFailed, model: m, ollamaInstalled: true) == "Download failed: retry")
    #expect(LocalModelMenu.text(.ready, model: m, ollamaInstalled: true) == "Local model: ready (qwen2.5:7b-instruct)")
    #expect(!LocalModelMenu.actionable(.ready) && !LocalModelMenu.actionable(.downloading(nil)))
    #expect(LocalModelMenu.actionable(.notRunning) && LocalModelMenu.actionable(.modelMissing) && LocalModelMenu.actionable(.downloadFailed))
}

@Test func approxDownloadSizes() {
    #expect(LocalModelMenu.approxDownloadGB(model: "qwen2.5:7b-instruct") == "4.7")
    #expect(LocalModelMenu.approxDownloadGB(model: "qwen2.5:3b-instruct") == "1.9")
    #expect(LocalModelMenu.approxDownloadGB(model: "other") == "?")
}

@Test func warmScheduleOnlyWhileListening() {
    let t0 = ContinuousClock.now
    #expect(WarmPolicy.shouldWarm(now: t0, last: nil, listening: true, status: .ready))
    #expect(!WarmPolicy.shouldWarm(now: t0 + .seconds(600), last: t0, listening: true, status: .ready))
    #expect(WarmPolicy.shouldWarm(now: t0 + .seconds(1200), last: t0, listening: true, status: .ready))
    #expect(!WarmPolicy.shouldWarm(now: t0 + .seconds(5000), last: t0, listening: false, status: .ready))
    #expect(!WarmPolicy.shouldWarm(now: t0, last: nil, listening: true, status: .modelMissing))
}

/// A Mac on an earlier default keeps it until the new one is downloaded; a model the user named is never replaced.
@Test(arguments: [
    (nil, ["qwen2.5:7b-instruct:x"], "new:9b", nil),                                  // nothing usable: download the new one
    (nil, ["qwen2.5:7b-instruct", "new:9b"], "new:9b", nil),                          // both: use the new one
    (nil, ["qwen2.5:7b-instruct"], "qwen2.5:7b-instruct", "new:9b"),                  // old only: keep it, offer the new one
    ("llama3.1:8b", ["qwen2.5:7b-instruct"], "llama3.1:8b", nil),                     // the user's choice stands
] as [(String?, [String], String, String?)])
func earlierDefaultStandsInUntilTheNewOneIsDownloaded(configured: String?, installed: [String], model: String, offer: String?) {
    let got = LocalModelChoice.resolve(configured: configured, recommended: "new:9b", installed: Set(installed))
    #expect(got.model == model && got.offer == offer)
    #expect(LocalModelChoice.resolve(configured: nil, recommended: "qwen2.5:7b-instruct", installed: ["qwen2.5:7b-instruct"]) == ("qwen2.5:7b-instruct", nil))
}
