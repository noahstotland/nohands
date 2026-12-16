import Foundation

/// One command NoHands ran lately, as the next model request sees it (NH-235).
public struct RecentCommand: Equatable, Sendable {
    /// The words spoken. Empty when the words are text the command typed, set, searched for or found: that text
    /// goes to the model as its length only, here as in History.
    public var phrase: String
    /// What ran: each action's kind and what it was aimed at (`ActionSummary.described`), or `task, n steps`.
    public var did: String
    /// How it ended: `ok`, `FAILED: <why>`, `done: <text>`, `stuck: <text>` or `stopped`.
    public var result: String
    /// The app in front when it ran.
    public var app: String
    /// Titles of the browser tabs that opened after it.
    public var openedTabs: [String] = []
    /// Seconds since it ran; set by `RecentMemory.recalled`.
    public var secondsAgo = 0

    public init(phrase: String, did: String, result: String, app: String) {
        self.phrase = phrase; self.did = did; self.result = result; self.app = app
    }

    /// A grammar command. `failure` is the executor's message, already cleared of file names.
    public static func grammar(phrase: String, actions: [Action], failure: String?, app: String) -> RecentCommand {
        RecentCommand(phrase: actions.contains(where: \.wordsAreItsText) ? "" : phrase,
                      did: ActionSummary.described(actions, targets: [:]),
                      result: failure.map { "FAILED: " + $0 } ?? "ok", app: app)
    }

    /// A model task: its request, how many steps ran and how it ended (`done: <text>`, `stuck: <text>`, `stopped`).
    public static func task(goal: String, steps: Int, result: String, app: String) -> RecentCommand {
        RecentCommand(phrase: goal, did: "task, \(steps) step\(steps == 1 ? "" : "s")", result: result, app: app)
    }
}

extension Action {
    /// True when the spoken words hold text the action types, sets, searches for or finds. No `default`: a new action
    /// must choose.
    var wordsAreItsText: Bool {
        switch self {
        case .typeText, .typeInto, .setValue, .clipboardSet, .search, .searchSite, .findOnPage, .editText, .rewriteText, .skill:
            return true
        case .pressKey, .click, .pressMouse, .releaseMouse, .moveCursor, .scroll, .showGrid, .zoomGrid, .showLabels,
             .hideOverlay, .setMode, .setSpokenFeedback, .adjustLook, .openApp, .openFile, .openURL, .moveWindow, .wait, .checkMedia,
             .ignore, .clearField, .selectOption, .setChecked, .setExpanded, .focusElement, .scrollTo, .scrollIn, .drag,
             .clickIn, .menuItem, .closeApp, .windowAction, .readClipboard, .readPage, .readValue, .readNotifications,
             .dismissNotifications, .waitFor, .closeTab, .closeWindow, .selectTab, .goToTab, .closeOtherTabs, .listTabs,
             .media, .volume, .system, .look, .readSelection:
            return false
        }
    }
}

/// The last few commands, oldest first, in memory only (NH-235): what a model request is told was just done, so
/// "that", "it", "again" and "the new tab" have something to refer to. Never logged or written to disk.
public struct RecentMemory: Sendable {
    public static let limit = 6
    public static let window: Duration = .seconds(300)
    /// Tabs kept per command.
    public static let tabLimit = 4

    private struct Entry: Sendable {
        var id: Int
        var at: ContinuousClock.Instant
        var command: RecentCommand
    }
    private var entries: [Entry] = []
    private var nextID = 1

    public init() {}

    /// Keeps `command` as the newest, dropping the oldest past `limit`. Returns its id, for `opened(tabs:after:)`.
    @discardableResult
    public mutating func record(_ command: RecentCommand, at now: ContinuousClock.Instant) -> Int {
        let id = nextID
        nextID += 1
        entries.append(Entry(id: id, at: now, command: command))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        return id
    }

    /// Tabs that opened after command `id` ran: they are what it caused.
    public mutating func opened(tabs titles: [String], after id: Int) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].command.openedTabs = Array((entries[i].command.openedTabs + titles).prefix(Self.tabLimit))
    }

    public mutating func clear() { entries = [] }

    /// The commands that ran within `window` of `now`, oldest first, each with its age.
    public func recalled(now: ContinuousClock.Instant) -> [RecentCommand] {
        entries.compactMap { entry in
            let age = entry.at.duration(to: now)
            guard age < Self.window else { return nil }
            var command = entry.command
            command.secondsAgo = max(0, Int(age.components.seconds))
            return command
        }
    }
}

/// The order browser tabs opened in, kept between commands and tasks (NH-235), so "that tab" and "the new tab" can
/// mean the tab that opened last. It is fed every read of a browser's windows. Tab and window ids are the Mac
/// layer's: one tab keeps one id, and an id is never given to another tab. A tab counts as opened only when it shows
/// up in a window whose read before was complete and had tabs: a window seen for the first time, or one whose read
/// was cut short, may only be showing tabs that were there all along.
public struct TabArrivals: Sendable {
    /// How long a tab stays "the new tab" for a phrase that otherwise opens one.
    public static let fresh: Duration = .seconds(120)
    static let idLimit = 4096

    private struct Arrival: Sendable {
        var serial: Int
        var at: ContinuousClock.Instant
    }
    private var known: Set<String> = []
    /// Windows whose last read was complete and had tabs.
    private var whole: Set<String> = []
    private var arrived: [String: Arrival] = [:]
    private var serial = 0

    public init() {}

    /// Takes one read. Returns the tabs that opened since the read before, in strip order.
    @discardableResult
    public mutating func see(_ windows: [BrowserWindow], now: ContinuousClock.Instant) -> [BrowserTab] {
        if known.count > Self.idLimit { self = TabArrivals() }
        var opened: [BrowserTab] = []
        for window in windows {
            let sure = window.complete && whole.contains(window.id)
            for tab in window.tabs where known.insert(tab.id).inserted {
                guard sure else { continue }
                serial += 1
                arrived[tab.id] = Arrival(serial: serial, at: now)
                opened.append(tab)
            }
            if window.complete, !window.tabs.isEmpty { whole.insert(window.id) } else { whole.remove(window.id) }
        }
        return opened
    }

    /// The index in `tabs` of the tab that opened last. nil when none of them opened while NoHands watched, when the
    /// one that opened last is already the active tab, or when it opened before `since`.
    public func newest(in tabs: [BrowserTab], since: ContinuousClock.Instant? = nil) -> Int? {
        let hits = tabs.indices.compactMap { i in arrived[tabs[i].id].map { (index: i, arrival: $0) } }
        guard let last = hits.max(by: { $0.arrival.serial < $1.arrival.serial }), !tabs[last.index].active else { return nil }
        if let since, last.arrival.at < since { return nil }
        return last.index
    }
}
