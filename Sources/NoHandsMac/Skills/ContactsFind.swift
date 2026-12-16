import Foundation
import Contacts
import NoHandsCore

/// Reads every contact's names and handles. The real one is `AddressBookReader`; tests use a fake.
public protocol ContactReading: Sendable {
    func contacts() async throws -> [ContactRecord]
}

/// `contacts.find(name)` (plan S4): the contacts whose names match what was said, by spelling and by sound, best
/// first, with their phone numbers and email addresses for the step that sends. Class `reads_private`; needs the
/// Contacts grant, which `SkillRunner` asks for the first time. Nothing read here is logged except under the private
/// marker, and the HUD lines name no contact.
@MainActor public struct ContactsFind: SkillExecuting {
    public let skill = "contacts.find"
    public let grants: [SkillGrant] = [.contacts]
    let reader: any ContactReading
    /// Local memory (plan S9): a relation the user named ("my boss") is looked up as the contact it stands for.
    let memory: @Sendable () -> MemoryBook

    public static let readFailedLine = "couldn't read Contacts: say it again"
    public static let noneLine = "no contact by that name"
    public static func foundLine(_ n: Int) -> String { n == 1 ? "found 1 contact" : "found \(n) contacts" }
    public static func chooseLine(_ n: Int) -> String { "\(n) contacts match: say the full name" }

    public init(reader: any ContactReading = AddressBookReader(),
                memory: @escaping @Sendable () -> MemoryBook = { MemoryStore.readDefault() }) {
        self.reader = reader; self.memory = memory
    }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let name = cleared.call.text("name") ?? ""
        let records: [ContactRecord]
        do { records = try await reader.contacts() } catch {
            PipelineLog.warning("contacts.find: read failed", detail: "\(error)")
            return .failed(Self.readFailedLine)
        }
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        let ranked = ContactMatch.rank(name, in: records, memory: memory())
        PipelineLog.info("contacts.find: \(ranked.count) of \(records.count) match", detail: ranked.map(\.label).joined(separator: ", "))
        guard !ranked.isEmpty else { return .value(.candidates([]), line: Self.noneLine) }
        let close = ContactMatch.close(ranked)
        if close.count >= 2 { return .needsChoice(Self.chooseLine(close.count), options: close) }
        return .value(.candidates(ranked), line: Self.foundLine(ranked.count))
    }
}

/// The address book through `CNContactStore`, read off the main actor.
public struct AddressBookReader: ContactReading {
    public init() {}

    public func contacts() async throws -> [ContactRecord] {
        try await Task.detached(priority: .userInitiated) { try Self.read() }.value
    }

    private static func read() throws -> [ContactRecord] {
        let keys: [CNKeyDescriptor] = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
                                       CNContactOrganizationNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey]
            .map { $0 as CNKeyDescriptor }
        var out: [ContactRecord] = []
        try CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
            func label(_ raw: String?) -> String? { raw.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } }
            let handles = c.phoneNumbers.map { SkillHandle(.phone, $0.value.stringValue, label: label($0.label)) }
                + c.emailAddresses.map { SkillHandle(.email, $0.value as String, label: label($0.label)) }
            out.append(ContactRecord(id: c.identifier, givenName: c.givenName, familyName: c.familyName, nickname: c.nickname,
                                     organization: c.organizationName, handles: handles))
        }
        return out
    }
}
