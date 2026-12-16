import Foundation

/// The backends the Model submenu can pick. `claudeFirst` and `off` stay file-only.
public enum BackendChoice: String, Sendable, CaseIterable {
    case auto, claude, local

    public var intentBackend: IntentBackend {
        switch self {
        case .auto: .auto
        case .claude: .claude
        case .local: .local
        }
    }

    /// What the Setup Assistant saves (NH-376), or nil for nothing. A key with the local model ready or on its way is
    /// `auto`: the local model first, Claude for what it cannot do. A key alone is `claude`, since on `auto` with no
    /// local model a rewrite of the selection asks for Ollama. "On this Mac" picked keeps requests on the Mac.
    public static func setup(key: Bool, localModel: Bool, pickedLocal: Bool) -> BackendChoice? {
        if localModel && (pickedLocal || !key) { return .local }
        guard key else { return nil }
        return localModel ? .auto : .claude
    }
}

/// Logic behind the Model submenu: the config patch and what each row shows.
public enum BackendMenu {
    public struct Row: Equatable, Sendable {
        public let choice: BackendChoice
        public let title: String
        public let checked: Bool
        public let enabled: Bool
    }

    /// `existing` (nil means no file, treated as `{}`) with `intentBackend` set to `choice` and nothing else changed.
    /// Same parse and format rules as `ClaudeKeyEntry.merged`, which it shares code with.
    public static func merged(existing: Data?, choice: BackendChoice) throws -> Data {
        try ConfigPatch.merged(existing: existing, key: "intentBackend", value: choice.rawValue)
    }

    /// `auto` with a key: the local model first, Claude for what it cannot do.
    static func handsOff(_ config: AppConfig) -> Bool { ClaudeHandoff.claudeConfig(config) != nil }

    /// The top menu item, from the backend actually in use (`auto` and `claudeFirst` show what they resolve to).
    public static func title(config: AppConfig) -> String {
        if handsOff(config) { return "Model: Local, then Claude" }
        switch config.effectiveBackend {
        case .claude: return "Model: Claude"
        case .local: return "Model: Local"
        case .off: return "Model: Off"
        }
    }

    public static func rows(config: AppConfig, keySavedThisSession: Bool) -> [Row] {
        let effective = config.effectiveBackend
        let hasKey = !(config.anthropicAPIKey ?? "").isEmpty
        let needsKey: String
        if hasKey {
            needsKey = ""
        } else if keySavedThisSession {
            needsKey = " (restart NoHands to use the new key)"
        } else {
            needsKey = " (choose Set Claude API key… first)"
        }
        let handsOff = handsOff(config)
        return [
            Row(choice: .auto, title: "Local first, then Claude" + needsKey, checked: handsOff, enabled: hasKey),
            Row(choice: .claude, title: "Claude" + needsKey, checked: effective == .claude, enabled: hasKey),
            Row(choice: .local, title: "Local model only", checked: effective == .local && !handsOff, enabled: true),
        ]
    }
}
