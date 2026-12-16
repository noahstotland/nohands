import Foundation
import Testing
@testable import NoHandsCore

@Test func backendMenuMerged() throws {
    let other = #"{"anthropicAPIKey": "sk-keep", "gridColumns": 12, "echoCancellation": false, "scale": 1.5, "extra": {"a": [1, 2]}}"#
    let cases: [(name: String, existing: String?, choice: BackendChoice, valid: Bool)] = [
        ("no file", nil, .local, true),
        ("empty object", "{}", .claude, true),
        ("other keys kept", other, .local, true),
        ("value replaced", #"{"intentBackend": "claude", "gridRows": 3}"#, .local, true),
        ("invalid json", #"{"intentBackend": "claude", "#, .local, false),
        ("array", "[]", .local, false),
        ("empty file", "", .claude, false),
    ]
    for c in cases {
        let data = c.existing.map { Data($0.utf8) }
        guard c.valid else {
            #expect(throws: ClaudeKeyEntry.Error.invalidJSON, "\(c.name)") { try BackendMenu.merged(existing: data, choice: c.choice) }
            continue
        }
        let out = try BackendMenu.merged(existing: data, choice: c.choice)
        #expect(out.last == 0x0A, "\(c.name): trailing newline")
        let object = try #require(try JSONSerialization.jsonObject(with: out) as? [String: Any], "\(c.name)")
        #expect(object["intentBackend"] as? String == c.choice.rawValue, "\(c.name): backend")
        if let data, let before = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (k, v) in before where k != "intentBackend" {
                #expect(NSDictionary(dictionary: [k: v]).isEqual(to: [k: object[k] as Any]), "\(c.name): \(k) kept")
            }
            #expect(object.count == Set(before.keys).union(["intentBackend"]).count, "\(c.name): no extra keys")
        }
        let loaded = try AppConfig.load(from: out, environment: [:])
        #expect(loaded.intentBackend.rawValue == c.choice.rawValue, "\(c.name): reads back")
    }
    // The untouched values keep their types, not just their text.
    let loaded = try AppConfig.load(from: BackendMenu.merged(existing: Data(other.utf8), choice: .local), environment: [:])
    #expect(loaded.gridColumns == 12 && loaded.echoCancellation == false && loaded.anthropicAPIKey == "sk-keep")
}

@Test func backendMenuTitleAndRows() {
    let needs = (key: "", none: " (choose Set Claude API key… first)", saved: " (restart NoHands to use the new key)")
    // (backend, key, title, the checked row): `auto` with a key is local first, then Claude (plan L6); the file-only
    // `claudeFirst` shows what it resolves to.
    let table: [(IntentBackend, Bool, String, BackendChoice?)] = [
        (.auto, true, "Model: Local, then Claude", .auto), (.auto, false, "Model: Local", .local),
        (.claudeFirst, true, "Model: Claude", .claude), (.claudeFirst, false, "Model: Local", .local),
        (.claude, true, "Model: Claude", .claude), (.claude, false, "Model: Off", nil),
        (.local, true, "Model: Local", .local), (.local, false, "Model: Local", .local),
        (.off, true, "Model: Off", nil),
    ]
    for (backend, hasKey, title, checked) in table {
        for saved in [true, false] {
            var config = AppConfig()
            config.intentBackend = backend
            config.anthropicAPIKey = hasKey ? "sk-test" : nil
            let name = "\(backend) key=\(hasKey) saved=\(saved)"
            #expect(BackendMenu.title(config: config) == title, "\(name): title")
            let rows = BackendMenu.rows(config: config, keySavedThisSession: saved)
            #expect(rows.map(\.choice) == [.auto, .claude, .local], "\(name): order")
            let suffix = hasKey ? needs.key : saved ? needs.saved : needs.none
            #expect(rows.map(\.title) == ["Local first, then Claude" + suffix, "Claude" + suffix, "Local model only"], "\(name): titles")
            #expect(rows.map(\.enabled) == [hasKey, hasKey, true], "\(name): enabled")
            #expect(rows.filter(\.checked).map(\.choice) == (checked.map { [$0] } ?? []), "\(name): checks")
        }
    }
}

/// A key from the Setup Assistant is local first, then Claude, once the local model is there (NH-376).
@Test func setupBackendChoice() {
    // (key, local model ready or downloading, "On this Mac" picked, saved)
    let table: [(Bool, Bool, Bool, BackendChoice?)] = [
        (true, true, false, .auto), (true, false, false, .claude), (true, true, true, .local),
        (false, true, false, .local), (false, true, true, .local), (false, false, false, nil),
    ]
    for (key, local, picked, saved) in table {
        #expect(BackendChoice.setup(key: key, localModel: local, pickedLocal: picked) == saved, "key=\(key) local=\(local) picked=\(picked)")
    }
}
