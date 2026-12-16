import Testing
@testable import NoHandsCore

@Test func installLocationFromBundlePath() {
    let home = "/Users/ada"
    let rows: [(String, InstallLocation)] = [
        ("/Applications/NoHands.app", .applications),
        ("/Applications/NoHands.app/", .applications),
        ("/Users/ada/Applications/NoHands.app", .applications),
        // A folder inside Applications is still a place macOS keeps permission grants, but not where we install.
        ("/Applications/Utilities/NoHands.app", .elsewhere),
        ("/Volumes/NoHands/NoHands.app", .diskImage),
        ("/private/var/folders/x1/abc/T/AppTranslocation/0F1E-22/d/NoHands.app", .translocated),
        ("/Users/ada/Downloads/NoHands.app", .elsewhere),
        ("/Users/ada/nohands/build/NoHands.app", .elsewhere),
        // Another user's Applications folder is not this user's.
        ("/Users/bob/Applications/NoHands.app", .elsewhere),
        // `swift run`: the bundle path is the build folder, which must never be copied over the installed app.
        ("/Users/ada/nohands/.build/arm64-apple-macosx/debug", .unbundled),
    ]
    for (path, expected) in rows {
        #expect(InstallLocation.classify(bundlePath: path, home: home) == expected, "\(path)")
    }
}

@Test func setupStepsAndGates() {
    for location in [InstallLocation.applications, .unbundled] {
        #expect(SetupFlow.steps(location: location) == [.welcome, .permissions, .brain, .ready], "\(location)")
    }
    for location in [InstallLocation.diskImage, .translocated, .elsewhere] {
        #expect(SetupFlow.steps(location: location) == [.welcome, .move, .permissions, .brain, .ready], "\(location)")
    }
    // (step, mic, accessibility, can continue)
    let gates: [(SetupStep, Bool, Bool, Bool)] = [
        (.permissions, true, true, true),
        (.permissions, true, false, false),
        (.permissions, false, true, false),
        (.welcome, false, false, true),
        (.brain, false, false, true),
    ]
    for (step, mic, ax, expected) in gates {
        #expect(SetupFlow.canContinue(from: step, micGranted: mic, accessibilityGranted: ax) == expected, "\(step) \(mic) \(ax)")
    }
    // (completed, mic, accessibility, shows)
    let launches: [(Bool, Bool, Bool, Bool)] = [
        (false, false, false, true),
        (false, true, false, true),
        (false, true, true, false),
        (true, false, false, false),
    ]
    for (completed, mic, ax, expected) in launches {
        #expect(SetupFlow.showOnLaunch(completed: completed, micGranted: mic, accessibilityGranted: ax) == expected,
                "\(completed) \(mic) \(ax)")
    }
}

@Test func setupTryItLetsOnlyItsThreeCommandsAndStopThrough() {
    let grammar = CommandGrammar()
    // (heard, attention word, lets through, row ticked; the row is checked on unaddressed words)
    let rows: [(String, String, Bool, SetupTryIt?)] = [
        ("show numbers", "", true, .showNumbers),
        ("hide", "", true, .hide),
        ("scroll down", "", true, .scrollDown),
        ("computer scroll down", "computer", true, nil),
        ("stop", "", true, nil),
        ("computer stop", "computer", true, nil),
        ("press return", "", false, nil),
        ("scroll up", "", false, nil),
        ("click 4", "", false, nil),
        ("start dictating", "", false, nil),
        ("go to sleep", "", false, nil),
        ("open safari", "", false, nil),
        ("send emily a message saying hi", "", false, nil),
        ("hello there how are you", "", false, nil),
    ]
    for (heard, word, allowed, row) in rows {
        #expect(SetupTryIt.allows(heard, grammar: grammar, attention: AttentionGate(configured: word)) == allowed, "\(heard)")
        if word.isEmpty { #expect(grammar.parse(heard).flatMap(SetupTryIt.row(for:)) == row, "\(heard)") }
    }
}
