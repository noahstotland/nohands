import Foundation
import NoHandsCore

/// `auto-packs.json` beside the `packs` folder (`~/.config/nohands/auto-packs.json`): the `AutoPackLedger`, written with
/// `ConfigFile`'s private-file steps (mode 600, symlinks refused). A missing, unreadable or corrupt file reads as empty.
public struct AutoPackLedgerFile: Sendable {
    public let path: URL

    public init(path: URL) { self.path = path }

    public func load() -> AutoPackLedger {
        guard let data = try? ConfigFile.readPrivateFile(at: path),
              let ledger = try? Self.decoder.decode(AutoPackLedger.self, from: data) else { return AutoPackLedger() }
        return ledger
    }

    public func save(_ ledger: AutoPackLedger) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try ConfigFile.writePrivateFile(try encoder.encode(ledger), at: path)
    }

    /// Records that the user removed pack `id`, so it is never installed again by itself.
    public func noteRemoved(_ id: String) throws {
        var ledger = load()
        guard !ledger.removed.contains(id) else { return }
        ledger.removed.append(id)
        try save(ledger)
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

/// Installs a registry pack, with no question, for an app with no pack that comes to the front (NH-244). It runs on
/// app activation only, never from the voice pipeline or the task loop, and a slow or failed fetch only skips the
/// install. Every check `PackFetcher` makes (signature, serial, hash, pack rules, id, version and apps) still applies;
/// only the y/N question of Browse and `pack install` is left out. It never replaces an installed pack.
@MainActor
public final class AutoPackInstaller {
    public typealias FetchIndex = @Sendable () async throws -> RegistryIndex
    public typealias FetchPack = @Sendable (RegistryEntry) async throws -> (data: Data, pack: AppPack)
    /// Makes a pack file for an app the registry has none for (NH-245); nil when nothing can go in one.
    public typealias MakePack = @MainActor (String) async -> Data?

    public enum Outcome: Equatable, Sendable {
        case skipped
        case nothingFound
        case installed(AppPack)
        /// The registry had none, so one was made from the app's menus (and the local model's wording).
        case made(AppPack)
        case failed(String)
    }

    /// After a failed fetch, no lookups for this long, so a Mac with no connection doesn't try on every app switch.
    static let retryAfterFailure: TimeInterval = 10 * 60

    private let store: PackStore
    private let ledger: AutoPackLedgerFile
    private let fetchIndex: FetchIndex
    private let fetchPack: FetchPack
    private let makePack: MakePack?
    private let now: @Sendable () -> Date
    private let own: String?
    private var index: (entries: [RegistryEntry], at: Date)?
    private var failedAt: Date?
    private var busy = false

    public init(store: PackStore, fetchIndex: @escaping FetchIndex, fetchPack: @escaping FetchPack, makePack: MakePack? = nil,
                now: @escaping @Sendable () -> Date = { Date() }, own: String? = Bundle.main.bundleIdentifier) {
        self.store = store
        ledger = store.ledger
        self.fetchIndex = fetchIndex
        self.fetchPack = fetchPack
        self.makePack = makePack
        self.now = now
        self.own = own
    }

    /// The installer for the configured registry, nil when `autoPacks` is off or the registry can't be used.
    public static func live(config: AppConfig, store: PackStore) -> AutoPackInstaller? {
        guard config.autoPacks, case .ready(let url, let keys) = RegistryStatus(config: config) else { return nil }
        let fetcher = PackFetcher(registry: url, trusting: keys, session: PackFetcher.session(), state: RegistryState())
        return AutoPackInstaller(store: store, fetchIndex: { try await fetcher.fetchIndex() },
                                 fetchPack: { try await fetcher.fetchVerifiedPack($0) },
                                 makePack: { await ModelPackMaker.make(bundleID: $0, config: config) })
    }

    /// Looks up the app now in front and installs its registry pack when the rules in `AutoPacks` allow. One lookup at
    /// a time; an activation during one is skipped.
    public func appCameToFront(_ bundleID: String?) async -> Outcome {
        let start = now()
        if busy { return .skipped }
        if let failedAt, start.timeIntervalSince(failedAt) >= 0, start.timeIntervalSince(failedAt) < Self.retryAfterFailure { return .skipped }
        guard let entries = try? store.list(),
              AutoPacks.shouldLookUp(bundleID, covered: AutoPacks.covered(installed: entries.compactMap(\.pack)),
                                     ledger: ledger.load(), now: start, own: own),
              let bundleID else { return .skipped }
        busy = true
        defer { busy = false }
        do {
            let listed = try await currentIndex(start)
            let installed = Set(try store.list().map(\.id))
            guard let entry = AutoPacks.pick(for: bundleID, in: listed, installed: installed, removed: ledger.load().removed) else {
                var fresh = ledger.load()
                fresh.checked[bundleID] = start
                try? ledger.save(fresh)
                return try await made(for: bundleID)
            }
            let fetched = try await fetchPack(entry)
            // The user may have installed or removed something while the pack downloaded.
            guard !(try store.list()).contains(where: { $0.id == entry.id }),
                  !ledger.load().removed.contains(entry.id) else { return .skipped }
            return .installed(try store.install(fetched.data))
        } catch {
            failedAt = start
            let message = (error as? FetchError)?.userMessage ?? PackStore.message(for: error)
            PipelineLog.warning("auto pack lookup failed", detail: message)
            return .failed(message)
        }
    }

    /// A pack made from the app's menus, installed when no pack covers the app by then, its id is not installed (so
    /// nothing is replaced) and the user never removed it. `.nothingFound` when there is no maker or nothing to make.
    private func made(for bundleID: String) async throws -> Outcome {
        guard let makePack, !ledger.load().removed.contains(PackDraft.id(for: bundleID)),
              let data = await makePack(bundleID) else { return .nothingFound }
        let pack = try PackFile.parse(data)
        let entries = try store.list()
        guard !ledger.load().removed.contains(pack.id), !entries.contains(where: { $0.id == pack.id }),
              !AutoPacks.covered(installed: entries.compactMap(\.pack)).contains(bundleID) else { return .skipped }
        return .made(try store.install(data))
    }

    /// The registry's entries, fetched again when the cached copy is a day old.
    private func currentIndex(_ now: Date) async throws -> [RegistryEntry] {
        if let index, now.timeIntervalSince(index.at) >= 0, now.timeIntervalSince(index.at) < AutoPacks.recheckAfter {
            return index.entries
        }
        let fetched = try await fetchIndex().packs
        index = (fetched, now)
        return fetched
    }
}
