import Foundation

/// The pages of the first-run Setup Assistant, in order.
public enum SetupStep: String, CaseIterable, Sendable {
    case welcome, move, permissions, brain, ready

    /// The name in the assistant's sidebar.
    public var title: String {
        switch self {
        case .welcome: "Welcome"
        case .move: "Install"
        case .permissions: "Permissions"
        case .brain: "Smart Commands"
        case .ready: "Ready"
        }
    }
}

/// Where the running app bundle lives, as far as installing it goes.
public enum InstallLocation: Equatable, Sendable {
    /// `/Applications` or `~/Applications`: installed.
    case applications
    /// Opened straight from the mounted disk image.
    case diskImage
    /// Gatekeeper's read-only copy of an app that was opened where it was downloaded.
    case translocated
    /// Anywhere else, such as Downloads or a developer's `build/` folder.
    case elsewhere
    /// Not an app bundle at all (`swift run`): there is nothing to move.
    case unbundled

    /// Classifies `bundlePath` (the running `.app`). `home` is the user's home folder.
    public static func classify(bundlePath: String, home: String) -> InstallLocation {
        let path = (bundlePath as NSString).standardizingPath
        guard path.hasSuffix(".app") else { return .unbundled }
        let parent = (path as NSString).deletingLastPathComponent
        let homeApps = ((home as NSString).appendingPathComponent("Applications") as NSString).standardizingPath
        if parent == "/Applications" || parent == homeApps { return .applications }
        if path.contains("/AppTranslocation/") { return .translocated }
        if path.hasPrefix("/Volumes/") { return .diskImage }
        return .elsewhere
    }
}

/// Which pages the assistant shows and when it may move on.
public enum SetupFlow {
    /// The pages for an app at `location`: the Install page only for an app bundle outside the Applications folders.
    public static func steps(location: InstallLocation) -> [SetupStep] {
        let movable = location != .applications && location != .unbundled
        return SetupStep.allCases.filter { $0 != .move || movable }
    }

    /// Whether Continue is enabled on `step`. NoHands can do nothing without the microphone and Accessibility, so
    /// the Permissions page waits for both; Screen Recording is optional.
    public static func canContinue(from step: SetupStep, micGranted: Bool, accessibilityGranted: Bool) -> Bool {
        step != .permissions || (micGranted && accessibilityGranted)
    }

    /// Whether the assistant opens by itself at launch: until it has been finished once, and only while a required
    /// permission is missing, so an existing install that already works is never interrupted.
    public static func showOnLaunch(completed: Bool, micGranted: Bool, accessibilityGranted: Bool) -> Bool {
        !completed && !(micGranted && accessibilityGranted)
    }
}

/// The three commands the Ready page lets a new user try while the assistant is still open (plan F5), in the order it
/// lists them. Anything else heard then is dropped before routing: a spoken "press return" must not press the window's
/// buttons, dictation must not type into it, and nothing goes to a model.
public enum SetupTryIt: String, CaseIterable, Sendable {
    case showNumbers = "show numbers"
    case hide
    case scrollDown = "scroll down"

    /// The row `actions` tick, or nil when they are not one of the three.
    public static func row(for actions: [Action]) -> SetupTryIt? {
        guard actions.count == 1 else { return nil }
        switch actions[0] {
        case .showLabels: return .showNumbers
        case .hideOverlay: return .hide
        case .scroll(.down, _): return .scrollDown
        default: return nil
        }
    }

    /// Whether the try-it state lets `transcript` through: a stop, or words the grammar reads as one of the three.
    public static func allows(_ transcript: String, grammar: CommandGrammar, attention: AttentionGate,
                              frontmost: String? = nil) -> Bool {
        if attention.isStop(transcript) { return true }
        var phrase = transcript
        if case .addressed(let rest) = attention.check(transcript) { phrase = rest }
        return grammar.parse(phrase, frontmost: frontmost).flatMap(row(for:)) != nil
    }
}
