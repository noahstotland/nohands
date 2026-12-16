import Foundation
import NoHandsCore

/// `messages.read_thread(recipient, count, about)` (plan C1): the last messages of the thread with `recipient`, as
/// turns. Class `reads_private`. It reads the thread open in Messages, through Accessibility; when the open thread is
/// not the recipient's it says so and reads nothing (`messages.open_thread` opens it). With `messagesDatabase` on
/// and a recipient that is an address, it reads `chat.db` instead (decision D2), which needs Full Disk Access.
/// `about` narrows nothing here: the writer (L3) and the answer (C6) use it. Secure input or a focused password field
/// withholds either read.
@MainActor public final class MessagesReadThread: SkillExecuting {
    public let skill = "messages.read_thread"
    let source: any ThreadSource
    let database: any MessagesDatabase
    let useDatabase: @MainActor () -> Bool

    public init(source: any ThreadSource = AXThreadWalker(), database: any MessagesDatabase = SQLiteMessagesDatabase(),
                useDatabase: @escaping @MainActor () -> Bool = MessagesReadThread.configSaysDatabase) {
        self.source = source; self.database = database; self.useDatabase = useDatabase
    }

    public var grants: [SkillGrant] { useDatabase() ? [.accessibility, .fullDiskAccess] : [.accessibility] }

    /// The handle when the recipient is one (the bench lets only the user's own thread be read); nil address for a name.
    public func effect(of call: SkillCall) -> SkillEffect? { MessagesSkill.effect(call) }

    /// `messagesDatabase` from the config file, read at each call so a change needs no restart.
    public static func configSaysDatabase() -> Bool {
        let data = try? Data(contentsOf: ConfigFile.defaultURL)
        return (try? AppConfig.load(from: data, environment: [:]))?.messagesDatabase ?? false
    }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let recipient = cleared.call.text("recipient") ?? ""
        let limits = ThreadLimits(count: cleared.call.integer("count"))
        let source = self.source
        if useDatabase(), MessagesHistory.isAddress(recipient) {
            if let why = source.withheld(.messages) { return .failed(why) }
            let database = self.database
            let rows = await Task.detached { () -> Result<[MessagesDatabaseRow], MessagesDatabaseError> in
                Result { () throws(MessagesDatabaseError) in
                    try database.messages(address: recipient, limit: limits.count, since: nil, fromMeOnly: false)
                }
            }.value
            if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
            switch rows {
            case .failure(.cannotOpen): return .failed(AutomationAccess.missingLine(.fullDiskAccess, status: .denied) ?? "")
            case .failure(.noThread): return .failed(ThreadReader.notOpenLine(recipient))
            case .failure(.query): return .failed("couldn't read the Messages database")
            case .success(let rows):
                let turns = ThreadReader.prepared(MessagesHistory.turns(rows), limits).turns
                guard !turns.isEmpty else { return .failed(ThreadReader.emptyLine) }
                return .value(.turns(turns), line: ThreadReader.readLine(count: turns.count, title: recipient))
            }
        }
        // The walk takes up to a second: off the main actor.
        let outcome = await Task.detached { source.read(.messages, limits: limits) }.value
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        switch outcome {
        case .withheld(let why): return .failed(why)
        case .noWindow: return .failed(ThreadReader.notOpenLine(recipient))
        case .read(let thread):
            guard let title = thread.title else { return .failed(ThreadReader.unknownThreadLine(recipient)) }
            guard ThreadReader.isThread(title, of: recipient) else {
                return .failed(ThreadReader.wrongThreadLine(open: title, recipient: recipient))
            }
            guard !thread.turns.isEmpty else { return .failed(ThreadReader.emptyLine) }
            return .value(.turns(thread.turns), line: ThreadReader.readLine(count: thread.turns.count, title: title))
        }
    }
}
