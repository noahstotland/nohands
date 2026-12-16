import Foundation
import Testing
import NoHandsCore
@testable import NoHandsMac

/// The memory file is created owner-only, and a file the user broke is read as empty and never overwritten.
@MainActor @Test func theMemoryFileIsOwnerOnlyAndACorruptOneIsKept() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nohands-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("memory.json")
    let store = MemoryStore(url: url)
    #expect(store.run(.list).line == MemoryStep.nothingLine)
    let said = try #require(MemoryCommand.parse("remember my boss is Dana Whitfield"))
    #expect(store.run(said).line == "remembered: my boss is Dana Whitfield")
    #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
    #expect(store.run(.forgetAll).needsYes && store.book().name(for: "my boss") == "Dana Whitfield")
    #expect(store.run(.forgetAll, confirmed: true).line == MemoryStep.forgotAllLine && store.book().isEmpty)

    try Data("{broken".utf8).write(to: url)
    #expect(store.book().isEmpty)
    #expect(store.run(said).line == MemoryStore.unreadableLine)
    #expect(try String(contentsOf: url, encoding: .utf8) == "{broken")
}
