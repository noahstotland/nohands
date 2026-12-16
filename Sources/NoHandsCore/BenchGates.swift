import Foundation

/// The bench's gate on every skill call during a `task-bench` run (plan M2). `SkillRunner` holds one for the whole run
/// and asks it before grants, consent and the executor, so a bench run has no path to a skill around it.
public struct BenchSinkGate: Equatable, Sendable {
    /// The scenario's assistant block; nil for a GUI scenario, which runs no skill.
    public var spec: AssistantSpec?
    /// The user's sinks; nil when none were given (then no own address matches, and the scratch names are the defaults).
    public var settings: SinkSettings?

    public init(spec: AssistantSpec?, settings: SinkSettings?) { self.spec = spec; self.settings = settings }

    /// Nil to let `call` run, else why not. `effect` is what the executor says the call touches; a call that sends or
    /// writes to a sink area must state it, or it is refused.
    public func refusal(_ call: SkillCall, effect: SkillEffect?) -> String? {
        guard let spec else { return "\(call.name) can't run in a bench scenario with no assistant block" }
        let writes = SkillCatalog.named(call.name)?.consequence == .sends || ScenarioSink.area(writtenBy: call.name) != nil
        if writes && effect == nil { return "\(call.name) can't say where it writes, so the bench refuses it" }
        let stated = SkillEffect(skill: call.name, address: effect?.address, container: effect?.container)
        return spec.refusal(stated, settings: settings ?? SinkSettings(ownAddress: ""))
    }
}

/// The GUI side of the bench's safety in an assistant scenario: the model's screen actions never send. While Messages,
/// Mail or Notification Center (whose reply field sends) is in front, only reading, waiting, scrolling, overlays,
/// opening another app and skills run, so a message goes out only through a skill and `BenchSinkGate`. Opening Messages
/// or Mail, or a URL in one, is refused anywhere, so a step cannot bring one forward and type into it before the check
/// sees it in front.
public enum BenchFence {
    static let apps: Set<String> = ["messages", "mail", "notification center", "notificationcenter"]

    static func fenced(_ app: String?) -> Bool { app.map { apps.contains($0.lowercased()) } ?? false }

    /// Nil to let `action` run with `front` in front, else why not. An unknown front app counts as fenced.
    public static func refusal(_ action: Action, front: String?) -> String? {
        switch action {
        case .openApp(let app) where fenced(app), .openURL(_, app: let app?) where fenced(app):
            return "the bench doesn't open \(app): use a skill"
        case .openApp, .openURL:
            return nil
        case .skill, .wait, .waitFor, .look, .ignore, .readPage, .readValue, .readClipboard, .readNotifications, .listTabs,
             .checkMedia, .scroll, .scrollTo, .scrollIn, .moveCursor, .showGrid, .zoomGrid, .showLabels, .hideOverlay:
            return nil
        default:
            guard front == nil || fenced(front) else { return nil }
            return "the bench doesn't act in \(front ?? "an unknown app") on screen: use a skill"
        }
    }
}
