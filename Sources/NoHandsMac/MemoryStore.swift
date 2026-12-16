import Foundation
import NoHandsCore

/// What the writer needs of memory (plan S9): the book, and the two ways the user confirms an entry mid-send.
@MainActor public protocol MemoryKeeping: AnyObject {
    func book() -> MemoryBook
    /// The user answered "who is your boss?": keep it. Returns the row's line, or nil when it could not be kept.
    @discardableResult func keep(_ edit: MemoryEdit) -> String?
    /// The user chose a contact from a question: keep it only if they say "remember that" next. Nil clears it.
    func offer(_ edit: MemoryEdit?)
}

/// Local memory (plan S9) in `~/.config/nohands/memory.json`: folder 700, file 600 from the first write (written through
/// a private temp file and a rename, never chmod after), small and readable so the user can edit it. Read on every use,
/// so a hand edit counts at once. A missing file is empty; a corrupt one reads as empty with one log line and is never
/// overwritten (the user's own edit is not lost). Nothing here reaches the network: the conversation request carries
/// `MemoryBook.promptLines` only, which the pipeline hands the task runner.
@MainActor public final class MemoryStore: MemoryKeeping {
    nonisolated public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/nohands/memory.json")
    }

    public static let unreadableLine = "can't read memory.json: fix or delete it in ~/.config/nohands"
    public static let unwritableLine = "couldn't save that: check ~/.config/nohands"

    let url: URL
    /// The last entry kept this session, for "forget that".
    private(set) var lastKept: MemoryEdit?
    /// A contact the user just chose, kept on "remember that".
    private(set) var offered: MemoryEdit?
    private var loggedProblem: String?

    public init(url: URL = MemoryStore.defaultURL) { self.url = url }

    public func book() -> MemoryBook { read().book }

    /// The book as `contacts.find` reads it, off the main actor: the default file, empty when unreadable.
    nonisolated public static func readDefault() -> MemoryBook {
        MemoryBook.decode((try? ConfigFile.readPrivateFile(at: defaultURL)) ?? nil).book
    }

    /// One memory phrase. `confirmed` is true only after the spoken yes "forget everything" asks for.
    public func run(_ command: MemoryCommand, confirmed: Bool = false) -> MemoryStep {
        let (book, problem) = read()
        if problem != nil, command != .list { return MemoryStep(line: Self.unreadableLine) }
        var step = MemoryStep.plan(command, book: book, lastKept: lastKept, offered: offered)
        if step.needsYes && !confirmed { return step }
        if let next = step.book {
            guard write(next) else { return MemoryStep(line: Self.unwritableLine) }
            if command == .forgetAll { step.line = MemoryStep.forgotAllLine }
            lastKept = step.kept
            if case .forgetLast = command { lastKept = nil }
            if step.kept != nil { offered = nil }
        }
        return step
    }

    @discardableResult public func keep(_ edit: MemoryEdit) -> String? {
        let line = run(.remember(edit)).line
        return line == edit.keptLine ? line : nil
    }

    public func offer(_ edit: MemoryEdit?) { offered = edit }

    private func read() -> (book: MemoryBook, problem: String?) {
        let data: Data?
        do { data = try ConfigFile.readPrivateFile(at: url) } catch {
            note("memory: could not read the file, using none", "\(error)")
            return (MemoryBook(), "\(error)")
        }
        let decoded = MemoryBook.decode(data)
        if let problem = decoded.problem { note("memory: the file is not valid JSON, using none", problem) } else { loggedProblem = nil }
        return decoded
    }

    /// One log line per problem, not one per read.
    private func note(_ line: String, _ detail: String) {
        guard loggedProblem != detail else { return }
        loggedProblem = detail
        PipelineLog.warning(line, detail: detail)
    }

    private func write(_ book: MemoryBook) -> Bool {
        do {
            try ConfigFile.writePrivateFile(try book.encoded(), at: url)
            return true
        } catch {
            PipelineLog.warning("memory: could not write the file", detail: "\(error)")
            return false
        }
    }
}
