import Foundation

/// `files.find(name, type, folder)` as pure rules (plan L4): which folders a spoken folder means, which extensions a
/// spoken type means, and which files fit, newest first. It finds; it never opens. A chain uses the one file it found
/// as `mail.draft`'s `attachment`.
public enum FileFind {
    public struct Entry: Equatable, Sendable {
        public var path: String
        public var modified: Date
        public var isDirectory: Bool
        public init(path: String, modified: Date, isDirectory: Bool = false) {
            self.path = path; self.modified = modified; self.isDirectory = isDirectory
        }
        public var name: String { (path as NSString).lastPathComponent }
    }

    /// The most files a choice offers.
    public static let maxChoices = 5

    /// The folders under the home folder a spoken folder means; every one of them when none was said or it is not
    /// one of these (a file is never looked for outside them).
    public static func folders(_ spoken: String?) -> [String] {
        let all = ["Downloads", "Desktop", "Documents"]
        guard let spoken else { return all }
        let words = RouterEval.normalize(spoken)
        let said = all.filter { words.contains($0.lowercased().dropLast()) }
        return said.isEmpty ? all : said
    }

    static let types: [String: Set<String>] = [
        "pdf": ["pdf"],
        "image": ["png", "jpg", "jpeg", "heic", "gif", "tiff", "webp"],
        "spreadsheet": ["xlsx", "xls", "numbers", "csv"],
        "document": ["pdf", "doc", "docx", "pages", "txt", "rtf", "md"],
        "presentation": ["key", "ppt", "pptx"],
        "archive": ["zip"],
    ]
    static let synonyms: [String: String] = [
        "pdfs": "pdf", "picture": "image", "photo": "image", "screenshot": "image", "png": "image", "jpg": "image",
        "jpeg": "image", "images": "image", "pictures": "image", "photos": "image", "screenshots": "image",
        "spreadsheets": "spreadsheet", "excel": "spreadsheet", "csv": "spreadsheet", "doc": "document", "docs": "document",
        "documents": "document", "word": "document", "slides": "presentation", "deck": "presentation",
        "keynote": "presentation", "zip": "archive",
    ]

    /// The extensions a spoken type means, nil when it names none (its words then count as name words).
    public static func extensions(_ type: String?) -> Set<String>? {
        guard let type else { return nil }
        for w in RouterEval.normalize(type).split(separator: " ").map(String.init) {
            if let set = types[w] ?? synonyms[w].flatMap({ types[$0] }) { return set }
        }
        return nil
    }

    static let filler: Set<String> = ["the", "a", "an", "my", "file", "called", "named", "i", "just", "downloaded", "latest",
                                      "newest", "last", "recent", "most", "saved", "s", "of", "from", "in", "on", "with"]

    static func words(_ s: String?) -> Set<String> {
        Set(RouterEval.normalize(s ?? "").split(separator: " ").map(String.init)).subtracting(filler)
    }

    /// The files that fit, newest first: no folders, no hidden files, the type's extensions, every name word in the
    /// file's name. A type that names no extensions ("invoice") is read as name words; "screenshot" also needs the word
    /// in the name.
    public static func rank(_ entries: [Entry], name: String?, type: String?) -> [Entry] {
        let exts = extensions(type)
        var need = words(name)
        if exts == nil { need.formUnion(words(type)) }
        if let t = type, words(t).contains(where: { $0.hasPrefix("screenshot") }) { need.insert("screenshot") }
        return entries.filter { e in
            guard !e.isDirectory, !e.name.hasPrefix(".") else { return false }
            if let exts, !exts.contains((e.name as NSString).pathExtension.lowercased()) { return false }
            let have = RouterEval.normalize((e.name as NSString).deletingPathExtension)
            return need.allSatisfy { w in have.split(separator: " ").contains { $0.hasPrefix(w) } }
        }.sorted { $0.modified > $1.modified }
    }

    public static func noneLine(_ name: String?, _ type: String?) -> String {
        let what = [name, type].compactMap { $0 }.map { ClaudeRequestBuilder.screenText($0, limit: 40) }.joined(separator: " ")
        return "no \(what.isEmpty ? "file" : what) found in Downloads, Desktop or Documents"
    }
    public static let whichLine = "which file?"

    /// The result for a chain: nothing found fails; with no name said ("the pdf I downloaded") the newest one; with a
    /// name, one match, or a choice among the newest few.
    public static func result(_ ranked: [Entry], name: String?, type: String?) -> SkillResult {
        func candidate(_ e: Entry) -> SkillCandidate { SkillCandidate(id: e.path, label: e.name) }
        guard let first = ranked.first else { return .failed(noneLine(name, type)) }
        if name == nil || ranked.count == 1 { return .value(.candidates([candidate(first)]), line: "found \(first.name)") }
        return .needsChoice(whichLine, options: ranked.prefix(maxChoices).map(candidate))
    }
}
