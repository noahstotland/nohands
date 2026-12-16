import Foundation

/// Today's date for the agent harness (plan A2): the model cannot resolve "tomorrow" or "Friday" without it. It goes in
/// the first user turn, after the cache breakpoint, never in the fixed system string.
public enum AgentClock {
    /// "Today: Wednesday 16 December 2026, 14:05, time zone Europe/London (UTC+00:00)". English names whatever the
    /// Mac's language, like the rest of the prompt; the offset is the one in force at `now` (summer time included).
    public static func line(_ now: Date, zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = zone
        f.dateFormat = "EEEE d MMMM yyyy, HH:mm"
        let seconds = zone.secondsFromGMT(for: now)
        let sign = seconds < 0 ? "-" : "+"
        let offset = String(format: "UTC%@%02d:%02d", sign, abs(seconds) / 3600, abs(seconds) % 3600 / 60)
        return "Today: \(f.string(from: now)), time zone \(zone.identifier) (\(offset))"
    }
}
