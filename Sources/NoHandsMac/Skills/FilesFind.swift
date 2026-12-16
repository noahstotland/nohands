import Foundation
import NoHandsCore

/// The files in one folder, not its subfolders: behind a protocol so the skill is tested without a disk.
public protocol FileListing: Sendable {
    func entries(in folder: URL) -> [FileFind.Entry]
}

public struct DiskFileListing: FileListing {
    public init() {}
    public func entries(in folder: URL) -> [FileFind.Entry] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                   options: [.skipsHiddenFiles])) ?? []
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return FileFind.Entry(path: url.path, modified: values?.contentModificationDate ?? .distantPast,
                                  isDirectory: values?.isDirectory ?? false)
        }
    }
}

/// `files.find(name, type, folder)`, class `reads_private`: finds a file in Downloads, Desktop or Documents without
/// opening it, for a later step of a chain (L4). The path stays in code (`SkillCandidate.id`); only the file's name
/// reaches a prompt or the HUD.
@MainActor public struct FilesFind: SkillExecuting {
    public let skill = "files.find"
    public let grants: [SkillGrant] = []
    let listing: any FileListing
    let home: URL

    public init(listing: any FileListing = DiskFileListing(), home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.listing = listing; self.home = home
    }

    /// It reads the folders it searches and writes nothing.
    public func effect(of call: SkillCall) -> SkillEffect? {
        SkillEffect(skill: skill, container: FileFind.folders(call.text("folder")).joined(separator: ", "))
    }

    public func run(_ cleared: ClearedSkillCall) async -> SkillResult {
        let call = cleared.call
        let entries = FileFind.folders(call.text("folder")).flatMap { listing.entries(in: home.appendingPathComponent($0)) }
        if Task.isCancelled { return .failed(ActionExecutor.cancelled) }
        let ranked = FileFind.rank(entries, name: call.text("name"), type: call.text("type"))
        return FileFind.result(ranked, name: call.text("name"), type: call.text("type"))
    }
}
