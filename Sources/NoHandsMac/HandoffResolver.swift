import Foundation
import NoHandsCore

/// The Claude resolver a hand-off (plan L6) runs on: built only when `ModelRoute` sends `.handoff` to Claude, so with
/// `intentBackend` `local` (or `auto` with no key) there is none.
public enum HandoffResolver {
    public static func make(config: AppConfig) -> (any IntentResolving)? {
        guard ModelRoute.host(for: .handoff, config: config) == .claude, let claude = ClaudeHandoff.claudeConfig(config) else { return nil }
        return ClaudeIntentResolver(config: claude)
    }
}
