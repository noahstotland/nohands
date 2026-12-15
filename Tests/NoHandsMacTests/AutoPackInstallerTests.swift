import Foundation
import os
import Testing
@testable import NoHandsCore
@testable import NoHandsMac

private let notes = Data(#"{"format":1,"id":"notes-extras","name":"Notes","version":"1.0.0","author":"","bundleIDs":["com.apple.Notes"],"commands":[{"phrases":["new note"],"actions":[{"kind":"press_key","key":"n","modifiers":["command"]}]}]}"#.utf8)
private let notesEntry = RegistryEntry(id: "notes-extras", name: "Notes", author: "", version: "1.0.0", description: "", bundleIDs: ["com.apple.Notes"],
                                       url: URL(string: "https://packs.example.org/n.json")!, sha256: String(repeating: "0", count: 64))

private final class Calls: Sendable {
    private let n = OSAllocatedUnfairLock(initialState: 0)
    func bump() { n.withLock { $0 += 1 } }
    var count: Int { n.withLock { $0 } }
}

@MainActor
private func installer(_ dir: URL, failing: Bool = false, calls: Calls = Calls()) -> AutoPackInstaller {
    AutoPackInstaller(store: PackStore(root: dir.appendingPathComponent("packs"), postsChanges: false),
                      fetchIndex: { calls.bump(); if failing { throw FetchError.noConnection }; return RegistryIndex(serial: 1, packs: [notesEntry]) },
                      fetchPack: { _ in (notes, try PackFile.parse(notes)) }, own: "com.nohands")
}

/// A registry pack is installed once for an app with none, never again after the user removes it, and the registry's
/// "nothing for this app" answer is kept a day.
@MainActor @Test func installsOnceAndRespectsRemovalAndMisses() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nohands-auto-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = PackStore(root: dir.appendingPathComponent("packs"), postsChanges: false), calls = Calls()
    let auto = installer(dir, calls: calls)
    guard case .installed(let pack) = await auto.appCameToFront("com.apple.Notes") else { Issue.record("not installed"); return }
    #expect(try pack.id == "notes-extras" && store.list().map(\.id) == ["notes-extras"])
    #expect(await auto.appCameToFront("com.apple.Notes") == .skipped)  // covered now
    try store.remove("notes-extras")
    #expect(try await auto.appCameToFront("com.apple.Notes") == .nothingFound && store.list().isEmpty)
    #expect(await auto.appCameToFront("com.apple.Notes") == .skipped)  // checked today
    #expect(await auto.appCameToFront("com.other") == .nothingFound && calls.count == 1)  // the index is reused
}

/// A failed fetch installs nothing, and the next app switches don't try again for a while.
@MainActor @Test func aFailedFetchInstallsNothingAndBacksOff() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nohands-auto-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let calls = Calls(), auto = installer(dir, failing: true, calls: calls)
    #expect(await auto.appCameToFront("com.apple.Notes") == .failed(FetchError.noConnection.userMessage))
    #expect(await auto.appCameToFront("com.apple.Notes") == .skipped && calls.count == 1)
    #expect((try PackStore(root: dir.appendingPathComponent("packs"), postsChanges: false).list()).isEmpty)
}

/// With nothing in the registry for the app, a made pack is installed once, and never again after the user removes it.
@MainActor @Test func aMadePackIsInstalledOnceAndStaysRemoved() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nohands-auto-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = PackStore(root: dir.appendingPathComponent("packs"), postsChanges: false)
    let made = PackFile.encode(AppPack(id: PackDraft.id(for: "com.other"), name: "Other", bundleIDs: ["com.other"],
                                       phrases: ["new thing": [.pressKey(KeyChord(.n, [.command]))]]))
    let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_000_000))
    let auto = AutoPackInstaller(store: store, fetchIndex: { RegistryIndex(serial: 1, packs: [notesEntry]) },
                                 fetchPack: { _ in (notes, try PackFile.parse(notes)) }, makePack: { _ in made },
                                 now: { clock.withLock { $0 } }, own: "com.nohands")
    guard case .made(let pack) = await auto.appCameToFront("com.other") else { Issue.record("not made"); return }
    #expect(try pack.id == "com-other" && store.list().map(\.id) == ["com-other"])
    try store.remove("com-other")
    clock.withLock { $0 = $0.addingTimeInterval(2 * AutoPacks.recheckAfter) }
    #expect(try await auto.appCameToFront("com.other") == .nothingFound && store.list().isEmpty)
}
