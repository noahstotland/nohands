import Foundation

/// Skills that are grammar actions under another name (plan S6): a call maps to the one `Action` the grammar or the
/// intent decoder would make, and `ActionExecutor` runs that action on its own path, so every check on it (the file
/// guard, the address and search checks, the bench fence, `ShortcutGuard`) applies whichever side it came from.
/// Nothing here opens, reads or types; this is only the mapping.
public enum SkillActions {
    /// The skills adapted here. `notes.create` is not one: no grammar action makes a note.
    public static let adapted: Set<String> = [
        "files.open", "browser.open", "browser.search", "browser.tab_list", "browser.page_text", "clipboard.read",
        "clipboard.set", "app.open", "app.quit",
    ]

    /// What a web search with no site uses.
    public static let webSearchSite = "google.com"

    /// The action `call` stands for, or why it cannot run; nil for a skill not adapted here.
    public static func adapt(_ call: SkillCall) -> Result<Action, Refusal>? {
        let text = { (field: String) in call.text(field)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        switch call.name {
        case "files.open": return fileRequest(name: text("name"), kind: call.text("kind")).map { .success(.openFile($0)) }
            ?? .failure(.badFileName)
        case "browser.open":
            // The decoder's `open_url` check: http(s) only, a known site name or a domain.
            guard let url = WebAddress.url(for: spokenAddress(text("url"))) else { return .failure(.badAddress) }
            return .success(.openURL(url, app: nil))
        case "browser.search":
            let query = text("query")
            guard !query.isEmpty else { return .failure(.nothingToSearch) }
            let siteWords = text("site")
            if siteWords.isEmpty { return .success(.searchSite(query, site: webSearchSite)) }
            guard let site = SiteSearch.site(spoken: spokenAddress(siteWords)) else { return .failure(.unknownSite(siteWords)) }
            return .success(.searchSite(query, site: site))
        case "browser.tab_list": return .success(.listTabs)
        case "browser.page_text": return .success(.readPage)
        case "clipboard.read": return .success(.readClipboard)
        case "clipboard.set":
            let value = call.text("text") ?? ""
            return value.isEmpty ? .failure(.nothingToCopy) : .success(.clipboardSet(value))
        case "app.open": return text("app").isEmpty ? .failure(.noApp) : .success(.openApp(text("app")))
        case "app.quit": return text("app").isEmpty ? .failure(.noApp) : .success(.closeApp(text("app")))
        default: return nil
        }
    }

    /// The HUD line for an adapted skill that ran and read nothing.
    public static func doneLine(_ call: SkillCall) -> String {
        switch call.name {
        case "files.open": "opened"
        case "browser.open": "opened the site"
        case "browser.search": "searched"
        case "clipboard.set": "copied to the clipboard"
        case "app.open": "opened \(clean(call.text("app")))"
        case "app.quit": "quit \(clean(call.text("app")))"
        default: "done"
        }
    }

    /// The HUD line for a read; the data itself is for the answer step, never the HUD.
    public static func readLine(_ call: SkillCall, _ data: SkillData) -> String {
        switch (call.name, data) {
        case ("browser.tab_list", .list(let tabs)): tabs.count == 1 ? "read 1 tab" : "read \(tabs.count) tabs"
        case ("browser.page_text", _): "read the page"
        case ("clipboard.read", _): "read the clipboard"
        default: "read"
        }
    }

    /// Why a call was not mapped. Lines are short and say what to do next.
    public enum Refusal: Error, Equatable, Sendable {
        case badFileName, badAddress, nothingToSearch, unknownSite(String), nothingToCopy, noApp

        public var line: String {
            switch self {
            case .badFileName: "can't open a file by that name: say its name"
            case .badAddress: "can't open that address: say the website, like example.com"
            case .nothingToSearch: "say what to search for"
            case .unknownSite(let s): "no search page known for \(SkillActions.clean(s)): search the web instead"
            case .nothingToCopy: "nothing to copy"
            case .noApp: "say which app"
            }
        }
    }

    /// The file request for a spoken name: the grammar's own reading of "open <name>" when it has one ("the tax return
    /// pdf", "my last keynote", "downloads folder"), else the name as words of the kind asked. Nil for a name the decoder
    /// would refuse (a path, a drive, a control character).
    static func fileRequest(name: String, kind: String?) -> FileRequest? {
        guard FileRequest.isValidName(name) else { return nil }
        let tokens = CommandGrammar.normalize(name)
        if kind == "folder", let folder = StandardFolder(spoken: tokens.filter { !["the", "my", "folder"].contains($0) }) {
            return .folder(folder)
        }
        if kind != "folder", let parsed = CommandGrammar.parseOpenFile(tokens), case .openFile(let request)? = parsed.first,
           parsed.count == 1 {
            // `any` widens a plain name to folders too; a kind the words said ("the budget spreadsheet") stays.
            if kind == "any", case .named(let n, .file) = request { return .named(n, kind: .any) }
            return request
        }
        // Dots kept: "notes.txt" is a name, not two words.
        var words = name.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        while let first = words.first, ["the", "my"].contains(first) { words.removeFirst() }
        if kind == "folder", words.last == "folder", words.count > 1 { words.removeLast() }
        let joined = words.joined(separator: " ")
        guard FileRequest.isValidName(joined) else { return nil }
        return .named(joined, kind: kind == "folder" ? .folder : kind == "document" ? .document : kind == "any" ? .any : .file)
    }

    /// A site as the router writes it ("the new york times website", "weather dot com") as `WebAddress` reads it.
    static func spokenAddress(_ s: String) -> String {
        var words = s.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        if words.first == "the" { words.removeFirst() }
        if words.count > 1, ["website", "site", "homepage"].contains(words.last ?? "") { words.removeLast() }
        return words.joined(separator: " ").replacingOccurrences(of: " dot ", with: ".")
    }

    /// A name for a HUD line: one line, at most 40 characters.
    static func clean(_ s: String?) -> String {
        String((s ?? "").filter { !$0.isNewline }.trimmingCharacters(in: .whitespaces).prefix(40))
    }
}

/// The clipboard read rule: a password manager marks what it copies as concealed or transient (the nspasteboard.org
/// convention), and such content is never read into a prompt, a reading or the HUD. `clipboard.read` and the model's
/// `read_clipboard` both go through it.
public enum ClipboardPrivacy {
    /// Pasteboard types that mark the content as not to be read.
    public static let privateTypes: Set<String> = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]

    public static let withheldLine = "the clipboard holds a password or other private item, so NoHands didn't read it"

    /// The one-line reason to withhold the clipboard whose types are `types`; nil to read it.
    public static func withheld(types: [String]) -> String? {
        types.contains(where: privateTypes.contains) ? withheldLine : nil
    }
}
