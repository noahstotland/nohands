import Foundation
import AppKit
import Contacts
import EventKit
import NoHandsCore

/// The real grant checks. `request` asks where the app has the Info.plist string for it: Accessibility, Automation
/// (`NSAppleEventsUsageDescription`) and Contacts (`NSContactsUsageDescription`, plan S4). Calendars and Reminders
/// report their status; S5 adds their usage strings and the request. Full Disk Access cannot be asked for: the user
/// turns it on in Privacy settings.
@MainActor public struct MacGrantChecker: GrantChecking {
    public init() {}

    public func status(_ grant: SkillGrant) -> GrantStatus {
        switch grant {
        case .accessibility: return Permissions.accessibilityGranted(prompt: false) ? .granted : .denied
        case .automation(let app):
            guard let id = AutomationAccess.bundleID(forApp: app) else { return .unknown }
            return AutomationAccess.grantStatus(code: Self.determine(id, ask: false))
        case .contacts:
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .authorized: return .granted
            case .notDetermined: return .notAsked
            case .denied, .restricted: return .denied
            @unknown default: return .unknown
            }
        case .calendars: return Self.eventStatus(.event)
        case .reminders: return Self.eventStatus(.reminder)
        case .fullDiskAccess:
            let db = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")
            guard FileManager.default.fileExists(atPath: db.path) else { return .unknown }
            guard let handle = try? FileHandle(forReadingFrom: db) else { return .denied }
            try? handle.close()
            return .granted
        }
    }

    public func request(_ grant: SkillGrant) async -> GrantStatus {
        switch grant {
        case .accessibility:
            _ = Permissions.accessibilityGranted(prompt: true)
        case .automation(let app):
            guard let id = AutomationAccess.bundleID(forApp: app) else { return .unknown }
            // The call blocks until the user answers the prompt, so it never runs on the main thread.
            let code = await withCheckedContinuation { (done: CheckedContinuation<Int, Never>) in
                Thread.detachNewThread { done.resume(returning: Self.determine(id, ask: true)) }
            }
            return AutomationAccess.grantStatus(code: code)
        case .contacts:
            // Shows the system prompt the first time a skill needs Contacts; answers at once after that.
            _ = await Self.requestContacts()
        case .calendars, .reminders, .fullDiskAccess: break
        }
        return status(grant)
    }

    /// Off the main actor: Contacts calls back on a queue of its own.
    private nonisolated static func requestContacts() async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            CNContactStore().requestAccess(for: .contacts) { granted, _ in done.resume(returning: granted) }
        }
    }

    private nonisolated static func determine(_ bundleID: String, ask: Bool) -> Int {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return -1 }
        return Int(AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask))
    }

    private static func eventStatus(_ type: EKEntityType) -> GrantStatus {
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess: return .granted
        case .notDetermined: return .notAsked
        case .denied, .restricted, .writeOnly: return .denied
        @unknown default: return .unknown
        }
    }
}
