import Testing
import Foundation
@testable import NoHandsCore

@Test func appSleepRuleSleepsInListedAppsAndWakesOnlyWhatItPutToSleep() {
    let apps = ["us.zoom.xos", "com.apple.FaceTime"]
    let table: [(front: String?, asleep: Bool, byRule: Bool, want: AppSleepRule.Change)] = [
        ("us.zoom.xos", false, false, .sleep),          // a call app comes forward
        ("com.apple.facetime", false, false, .sleep),   // bundle IDs ignore case
        ("us.zoom.xos", true, false, .none),            // the user's own sleep stays
        ("us.zoom.xos", true, true, .none),             // already asleep by the rule
        ("com.apple.finder", true, true, .wake),        // the call app left the front
        ("com.apple.finder", true, false, .none),       // the user said "go to sleep": only "wake up" undoes it
        ("com.apple.finder", false, false, .none),      // awake, nothing listed
        (nil, true, true, .wake),
    ]
    for row in table {
        #expect(AppSleepRule.change(front: row.front, apps: apps, asleep: row.asleep, sleptByRule: row.byRule) == row.want,
                "\(row)")
    }
    #expect(AppSleepRule.change(front: "us.zoom.xos", apps: [], asleep: false, sleptByRule: false) == .none)
}

@Test func sleepInAppsParsesLeniently() throws {
    let table: [(String?, [String])] = [
        (nil, []),
        ("{}", []),
        (#"{"sleepInApps":[]}"#, []),
        (#"{"sleepInApps":"us.zoom.xos"}"#, []),
        (#"{"sleepInApps":["us.zoom.xos", 3, null, " ", " com.apple.FaceTime "]}"#, ["us.zoom.xos", "com.apple.FaceTime"]),
    ]
    for (json, want) in table {
        let c = try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:])
        #expect(c.sleepInApps == want, "\(json ?? "nil")")
    }
}
