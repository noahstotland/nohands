import Foundation

/// Closed sets of names NoHands already has at hand when a pause comes (NH-218): the visible elements' titles, the
/// running and installed apps, the front app's menu items, the front browser window's tab titles. A command that names
/// one of them is finished when the name is one whole known name and no other known name starts with it: "open safari"
/// is done unless "Safari Technology Preview" is also an app. A tab name already ends on the word "tab", so a tab
/// command only has to name an open tab (`TabMatch`, as the executor finds it). A set that is not at hand is nil, and
/// the command waits as before.
public struct KnownTargets: Sendable, Equatable {
    public enum Family: Sendable, Equatable { case element, app, menu, tab }

    /// The raw names, as the bench manifest lists them.
    public struct Names: Codable, Equatable, Sendable {
        public var elements: [String]?
        public var apps: [String]?
        public var menus: [String]?
        public var tabs: [String]?
        public init(elements: [String]? = nil, apps: [String]? = nil, menus: [String]? = nil, tabs: [String]? = nil) {
            self.elements = elements
            self.apps = apps
            self.menus = menus
            self.tabs = tabs
        }
    }

    /// Keys (`key(_:)`) of each set; nil when that set is not at hand.
    public let elements: Set<String>?
    public let apps: Set<String>?
    public let menus: Set<String>?
    /// The tabs' titles as read: `TabMatch` compares them its own way.
    public let tabs: [BrowserTab]?

    public static let none = KnownTargets()

    public init(elements: [String]? = nil, apps: [String]? = nil, menus: [String]? = nil, tabs: [String]? = nil) {
        func keys(_ names: [String]?) -> Set<String>? { names.map { Set($0.map(Self.key).filter { !$0.isEmpty }) } }
        self.elements = keys(elements)
        self.apps = keys(apps)
        self.menus = keys(menus)
        self.tabs = tabs.map { $0.map { BrowserTab(id: "", title: $0) } }
    }

    public init(_ names: Names) { self.init(elements: names.elements, apps: names.apps, menus: names.menus, tabs: names.tabs) }

    /// The form names are compared in: the click resolver's (`LabelAssigner.comparable`: lowercase, diacritics folded,
    /// every run of characters that are not letters or digits a word break, so "Save As…" is "save as").
    public static func key(_ name: String) -> String {
        LabelAssigner.comparable(name).joined(separator: " ")
    }

    /// The menu names a spoken `menu <words>` can press, from a walk of every menu level: the titles of items without
    /// a submenu, lookalike titles left out (`MenuMatch.firstMatch`'s candidates).
    public static func menuNames(_ entries: [MenuEntry]) -> [String] {
        entries.filter { !$0.hasSubmenu && !MenuMatch.isLookalike($0.title) }.map(\.title)
    }

    /// The family and spoken name of a command that names one thing: `click <name>` (any button, any count),
    /// `open <app>`, a spoken `menu <words>`, `switch to the <name> tab`. nil for anything else, a pack's exact menu
    /// step included.
    public static func named(_ actions: [Action]) -> (family: Family, name: String)? {
        guard actions.count == 1 else { return nil }
        switch actions[0] {
        case .click(.element(let name), _, _): return (.element, name)
        case .openApp(let name): return (.app, name)
        case .menuItem(let words, exact: false): return (.menu, words)
        case .goToTab(.named(let name)): return (.tab, name)
        default: return nil
        }
    }

    /// True when `actions` open a site in the default browser and the words after "open" or "go to" are one whole known
    /// site name (`WebAddress.knownSites`) that no other known site name starts with (NH-228): "open youtube" is done,
    /// "open google" may still become "open google maps". The site list is always at hand.
    public static func closesSite(_ phrase: String, actions: [Action]) -> Bool {
        guard actions.count == 1, case .openURL(_, app: nil) = actions[0] else { return false }
        let (words, dropped) = PhraseLead.strip(CommandGrammar.normalize(phrase))
        guard dropped != .none, !words.isEmpty else { return false }
        let key = words.joined(separator: " ")
        guard WebAddress.knownSites[key] != nil else { return false }
        return !WebAddress.knownSites.keys.contains { $0.hasPrefix(key + " ") }
    }

    /// True when `actions` name one thing that is one whole known name: its family's set is at hand, the name's key is
    /// in it and no other key starts with the name's key and a space (a tab: `TabMatch` finds an open tab), and the name
    /// is not one a near miss may never reach (`LabelAssigner.nearRefused`: a hard word such as close, quit, delete, send,
    /// empty or lock, a guarded verb, or a title that can't be taken back such as Don't Save or Discard). Elements, apps and menus
    /// need the exact key: a prefix or near match never closes early. A tab needs only what the executor will find
    /// (`TabMatch`: no fuzzy guess), since the word "tab" already ended the name.
    public func closes(_ actions: [Action]) -> Bool {
        guard let (family, name) = Self.named(actions) else { return false }
        let key = Self.key(name)
        let words = key.split(separator: " ").map(String.init)
        guard !words.isEmpty, !LabelAssigner.nearRefused(key) else { return false }
        let set: Set<String>?
        switch family {
        case .element: set = elements
        case .app: set = apps
        case .menu: set = menus
        case .tab: return tabs.map { TabMatch.best(name, in: $0) != nil } ?? false
        }
        guard let set, set.contains(key) else { return false }
        let longer = key + " "
        return !set.contains { $0.hasPrefix(longer) }
    }
}
